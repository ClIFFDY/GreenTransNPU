#!/usr/bin/env python3
"""LayerNorm pipeline-cut quantitative helper.

Reads a Vivado report_timing text report and the real-model run.log, produces:
  - a per-cone timing delay CSV
  - a self-contained SVG with timing-cone ledger, LN phase space-time diagram,
    and scheduler/bus accounting for the time-multiplexed NPU.
"""
import argparse
import csv
import math
import re
from pathlib import Path
from xml.sax.saxutils import escape

SURFACE = "#ffffff"
TEXT = "#191919"
TEXT2 = "#666666"
GRID = "#dddddd"
BLUE = "#257de0"
ORANGE = "#f47230"
AQUA = "#00b894"
YELLOW = "#f2a600"
CRIT = "#dc3c3d"

PHASES = [
    {"name": "PREP", "stages": 3, "cycles": 19, "tokens": 16,
     "desc": "p0 capture / p1 dequant+res / sum_x"},
    {"name": "VAR", "stages": 2, "cycles": 18, "tokens": 16,
     "desc": "d^2 / sum_sq"},
    {"name": "RSQRT", "stages": 0, "cycles": 9, "tokens": 1,
     "desc": "scalar step 0..7 + finalize"},
    {"name": "NORM", "stages": 3, "cycles": 19, "tokens": 16,
     "desc": "n0 load / n1 z=d*inv / n2 y*gamma+beta+q", "crit": True},
]

NORM_STAGES_CUR = ["n0: load x/g/b", "n1: z = d*inv", "n2: y=q(gamma,beta)"]
NORM_STAGES_CUT = ["n0: load x/g/b", "n1: z = d*inv", "n2a: prod=z*gamma",
                   "n2b: y=round+beta", "n2c: q=quant+clamp"]


def parse_timing(path):
    text = Path(path).read_text(encoding="utf-8", errors="ignore")
    blocks = re.split(r"(?=^Slack \()", text, flags=re.M)
    rows = []
    for b in blocks:
        m = re.search(r"^Slack \([^)]*\)\s*:\s*(-?[0-9.]+)ns", b, re.M)
        if not m:
            continue
        slack = float(m.group(1))
        src = re.search(r"^\s*Source:\s+(\S+)", b, re.M)
        dst = re.search(r"^\s*Destination:\s+(\S+)", b, re.M)
        delay = re.search(
            r"Data Path Delay:\s*([0-9.]+)ns\s*\(logic\s*([0-9.]+)ns"
            r".*?route\s*([0-9.]+)ns", b, re.S)
        levels = re.search(r"Logic Levels:\s*(\d+)", b)
        if not (src and dst and delay):
            continue
        rows.append({
            "slack": slack,
            "source": src.group(1),
            "destination": dst.group(1),
            "delay": float(delay.group(1)),
            "logic": float(delay.group(2)),
            "route": float(delay.group(3)),
            "levels": int(levels.group(1)) if levels else 0,
        })
    return rows


def group_cones(paths, budget):
    groups = {}
    for p in paths:
        base = re.sub(r"\[\d+\]", "", p["destination"])
        g = groups.setdefault(base, {
            "cone": base, "count": 0, "delay": 0.0, "logic": 0.0,
            "route": 0.0, "slack": 1e9, "levels": 0,
            "source": p["source"], "destination": p["destination"],
        })
        g["count"] += 1
        if p["delay"] >= g["delay"]:
            g["delay"] = p["delay"]
            g["logic"] = p["logic"]
            g["route"] = p["route"]
            g["slack"] = p["slack"]
            g["levels"] = p["levels"]
            g["source"] = p["source"]
            g["destination"] = p["destination"]
    out = list(groups.values())
    for g in out:
        g["stages"] = max(1, int(math.ceil(g["delay"] / budget)))
        g["extra"] = max(0, g["stages"] - 1)
    out.sort(key=lambda x: -x["delay"])
    return out


def parse_run_log(path):
    cats = {}
    p = Path(path)
    if p.exists():
        for line in p.read_text(encoding="utf-8", errors="ignore").splitlines():
            m = re.match(r"CAT\s+(\S+)\s+(-?\d+)", line)
            if m:
                cats[m.group(1)] = int(m.group(2))
            m = re.match(r"EXIT code=.*cycles=(\d+)", line)
            if m:
                cats.setdefault("exit_cycles", int(m.group(1)))
    return cats


def svg_text(x, y, s, size=12, fill=TEXT, anchor="start", weight="normal"):
    return (
        f'<text x="{x:.1f}" y="{y:.1f}" font-family="Segoe UI, Arial, sans-serif" '
        f'font-size="{size}" fill="{fill}" text-anchor="{anchor}" '
        f'font-weight="{weight}">{escape(str(s))}</text>'
    )


def svg_rect(x, y, w, h, fill, rx=0, stroke="none", dash=None, extra=""):
    d = f' stroke-dasharray="{dash}"' if dash else ""
    return (
        f'<rect x="{x:.1f}" y="{y:.1f}" width="{max(w, 0):.1f}" height="{h:.1f}" '
        f'rx="{rx}" fill="{fill}" stroke="{stroke}"{d} {extra}/>'
    )


def svg_line(x1, y1, x2, y2, stroke, width=1, dash=None):
    d = f' stroke-dasharray="{dash}"' if dash else ""
    return (
        f'<line x1="{x1:.1f}" y1="{y1:.1f}" x2="{x2:.1f}" y2="{y2:.1f}" '
        f'stroke="{stroke}" stroke-width="{width}"{d}/>'
    )


def hex_interp(a, b, t):
    pa = [int(a[i:i + 2], 16) for i in (1, 3, 5)]
    pb = [int(b[i:i + 2], 16) for i in (1, 3, 5)]
    return "#" + "".join(f"{int(round(x + (y - x) * t)):02x}" for x, y in zip(pa, pb))


def wrap_text(x, y, text, width_chars, size=12, fill=TEXT2, lh=17):
    out = []
    words = text.split()
    line = ""
    for w in words:
        cand = (line + " " + w).strip()
        if len(cand) > width_chars and line:
            out.append(svg_text(x, y, line, size=size, fill=fill))
            y += lh
            line = w
        else:
            line = cand
    if line:
        out.append(svg_text(x, y, line, size=size, fill=fill))
        y += lh
    return out, y


def build_report(args):
    timing_paths = parse_timing(args.timing)
    cones = group_cones(timing_paths, args.stage_budget)
    for c in cones:
        if "q_out_data_reg" in c["cone"]:
            break
    crit = max((c for c in cones if "u_ln" in c["cone"]), key=lambda c: c["delay"], default=None)
    if crit is None:
        crit = max(cones, key=lambda c: c["delay"])
    crit_delay = crit["delay"]

    cats = parse_run_log(args.run_log)
    ln_cycles = cats.get("ln", 0)
    model_total = cats.get("total", cats.get("exit_cycles", 0))
    rows_total = args.ln_calls * args.tokens
    vec_row_cycles = sum(p["cycles"] for p in PHASES)
    vec_total_cycles = vec_row_cycles * rows_total
    overhead_cycles = max(0, ln_cycles - vec_total_cycles)
    ln_per_row = (ln_cycles / rows_total) if rows_total else 0.0
    overhead_per_row = (overhead_cycles / rows_total) if rows_total else 0.0

    # Budget sweep for split of the critical NORM n2 cone.
    sweep = []
    for b in (4.5, 5.0, 5.5, 6.0, 6.5):
        n2_stages = max(1, int(math.ceil(crit_delay / b)))
        extra = n2_stages - 1
        row_cycles = vec_row_cycles + extra
        delta_ln = extra * rows_total
        pct_ln = 100.0 * delta_ln / ln_cycles if ln_cycles else 0.0
        pct_model = 100.0 * delta_ln / model_total if model_total else 0.0
        sweep.append({
            "budget": b, "n2_stages": n2_stages, "extra": extra,
            "row_cycles": row_cycles, "delta_ln": delta_ln,
            "pct_ln": pct_ln, "pct_model": pct_model,
        })
    chosen = min(sweep, key=lambda r: (abs(r["budget"] - args.stage_budget), r["extra"]))

    # ---------------- CSV ----------------
    csv_path = Path(args.out_csv)
    csv_path.parent.mkdir(parents=True, exist_ok=True)
    with csv_path.open("w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(["cone", "paths", "worst_data_ns", "logic_ns", "route_ns",
                    "route_pct", "worst_slack_ns", "logic_levels",
                    "stages_at_budget", "extra_stages", "sample_source"])
        for c in cones:
            route_pct = 100.0 * c["route"] / c["delay"] if c["delay"] else 0.0
            w.writerow([c["cone"], c["count"], f"{c['delay']:.3f}",
                        f"{c['logic']:.3f}", f"{c['route']:.3f}",
                        f"{route_pct:.1f}", f"{c['slack']:.3f}", c["levels"],
                        c["stages"], c["extra"], c["source"]])

    # ---------------- SVG ----------------
    W = 1320
    body = []
    y = 34

    body.append(svg_text(28, y, "LayerNorm pipeline-cut ledger + space-time + scheduler/bus impact",
                         size=20, weight="bold"))
    y += 24
    body.append(svg_text(28, y,
        f"Source: {Path(args.timing).name}, {Path(args.run_log).name}  |  "
        f"clock {args.clock_ns:.3f} ns ({1000.0/args.clock_ns:.1f} MHz)  |  "
        f"stage budget {args.stage_budget:.1f} ns  |  "
        f"WNS {min(p['slack'] for p in timing_paths):.3f} ns  |  "
        f"LN rows = {args.ln_calls} calls x {args.tokens} tokens = {rows_total}",
        size=12, fill=TEXT2))
    y += 28

    # Panel 1: timing cone ledger
    body.append(svg_text(28, y, "1. Routed timing-cone ledger (top paths grouped by endpoint)",
                         size=15, weight="bold"))
    y += 16
    # legend
    body.append(svg_rect(28, y, 12, 12, BLUE, rx=2))
    body.append(svg_text(46, y + 10, "logic", size=11, fill=TEXT2))
    body.append(svg_rect(104, y, 12, 12, ORANGE, rx=2))
    body.append(svg_text(122, y + 10, "route", size=11, fill=TEXT2))
    body.append(svg_line(190, y + 6, 230, y + 6, CRIT, width=2, dash="5 4"))
    body.append(svg_text(238, y + 10, f"stage budget {args.stage_budget:.1f} ns", size=11, fill=TEXT2))
    y += 22

    bar_x, bar_w = 360, 640
    max_delay = max([c["delay"] for c in cones] + [args.stage_budget + 1.0])
    scale = bar_w / max(max_delay, 1.0)
    bud_x = bar_x + args.stage_budget * scale
    for c in cones[:10]:
        label = c["cone"].replace("u_vec/u_ln/", "LN/").replace("u_sched/u_dma/", "DMA/")
        if len(label) > 43:
            label = label[:40] + "..."
        body.append(svg_text(bar_x - 8, y + 15, label, size=11, fill=TEXT, anchor="end"))
        lw = c["logic"] * scale
        rw = c["route"] * scale
        body.append(svg_rect(bar_x, y, lw, 20, BLUE, rx=2))
        body.append(svg_rect(bar_x + lw + 2, y, max(rw - 2, 0), 20, ORANGE, rx=2))
        body.append(svg_text(bar_x + lw + rw + 8, y + 14,
            f"{c['delay']:.2f} ns  slack {c['slack']:.2f}  |  "
            f"needs {c['stages']} stage(s) (+{c['extra']})"
            + ("  *route-dom" if (100.0*c["route"]/c["delay"] if c["delay"] else 0) > 60 else ""),
            size=11, fill=TEXT))
        y += 27
    # budget line across cone bars
    body.append(svg_line(bud_x, y - len(cones[:10]) * 27 - 4, bud_x, y - 4, CRIT, width=2, dash="5 4"))
    y += 6
    body.append(svg_text(28, y,
        f"Critical cone: {crit['cone']} = {crit['delay']:.3f} ns "
        f"(logic {crit['logic']:.3f} + route {crit['route']:.3f}, levels {crit['levels']}); "
        f"at {args.stage_budget:.1f} ns budget requires {chosen['n2_stages']} sub-stages in NORM n2.",
        size=12, fill=TEXT2))
    y += 17
    body.append(svg_text(28, y,
        "* route > 60%: scheduler/DMA/VEC cross-module control paths are placement/route dominated; "
        "they need register boundaries or floorplan fixes rather than LN datapath cuts alone.",
        size=11, fill=TEXT2))
    y += 24

    # Panel 2: LN phase timeline
    body.append(svg_text(28, y, "2. LayerNorm row schedule + NORM space-time diagram (16 slices/token)",
                         size=15, weight="bold"))
    y += 24
    tx0, tscale = 220, 13.0  # px per cycle
    phase_colors = [BLUE, ORANGE, AQUA, YELLOW]
    for ri, (label, extra_n) in enumerate([
        (f"current: {vec_row_cycles} cyc/row", 0),
        (f"NORM n2 x{chosen['n2_stages']}: {vec_row_cycles + chosen['extra']} cyc/row",
         chosen["extra"]),
    ]):
        body.append(svg_text(tx0 - 8, y + 14, label, size=11, anchor="end"))
        cx = tx0
        for pi, ph in enumerate(PHASES):
            cyc = ph["cycles"] + (extra_n if ph["name"] == "NORM" else 0)
            w = cyc * tscale
            body.append(svg_rect(cx, y, w - 2, 20, phase_colors[pi], rx=3))
            body.append(svg_text(cx + 4, y + 14, f"{ph['name']} {cyc}",
                                 size=10, fill=TEXT if pi in (2, 3) else SURFACE))
            cx += w
        if extra_n:
            body.append(svg_text(cx + 8, y + 14, f"+{extra_n} cycles/row", size=11, fill=CRIT))
        y += 28
    y += 6

    # phase table
    tx = 40
    body.append(svg_text(tx, y, "Phase", size=11, weight="bold"))
    body.append(svg_text(tx + 90, y, "stages", size=11, weight="bold"))
    body.append(svg_text(tx + 160, y, "tokens", size=11, weight="bold"))
    body.append(svg_text(tx + 230, y, "cycles", size=11, weight="bold"))
    body.append(svg_text(tx + 300, y, "util", size=11, weight="bold"))
    body.append(svg_text(tx + 370, y, "dataflow", size=11, weight="bold"))
    y += 16
    for ph in PHASES:
        util = (ph["tokens"] / (ph["tokens"] + max(ph["stages"] - 1, 0))) if ph["stages"] else "-"
        body.append(svg_text(tx, y, ph["name"], size=11))
        body.append(svg_text(tx + 90, y, str(ph["stages"]) if ph["stages"] else "serial", size=11))
        body.append(svg_text(tx + 160, y, str(ph["tokens"]), size=11))
        body.append(svg_text(tx + 230, y, str(ph["cycles"]), size=11))
        body.append(svg_text(tx + 300, y, f"{util:.1%}" if isinstance(util, float) else util, size=11))
        body.append(svg_text(tx + 370, y, ph["desc"], size=11, fill=TEXT2))
        y += 17
    y += 12

    # space-time grids for NORM
    def draw_grid(gx, gy, title, stages, stage_names, latency, tokens, cell_w=20, cell_h=18):
        out = []
        out.append(svg_text(gx, gy, title, size=12, weight="bold"))
        gx0 = gx + 118
        gy0 = gy + 10
        out.append(svg_text(gx0, gy0, "cycle ->", size=10, fill=TEXT2))
        for c in range(latency):
            if c < tokens + stages - 1 or c == latency - 1:
                out.append(svg_text(gx0 + c * cell_w + cell_w / 2, gy0 + 12, str(c),
                                    size=8, fill=TEXT2, anchor="middle"))
        for s in range(stages):
            yy = gy0 + 18 + s * cell_h
            name = stage_names[s] if s < len(stage_names) else f"S{s}"
            out.append(svg_text(gx + 112, yy + 13, name, size=9, anchor="end", fill=TEXT))
            for c in range(latency):
                tok = c - s
                x_cell = gx0 + c * cell_w
                if 0 <= tok < tokens:
                    fill = hex_interp("#9dc8f7", "#1757ac", tok / max(tokens - 1, 1))
                    txt_fill = TEXT if tok < 8 else SURFACE
                    out.append(svg_rect(x_cell + 1, yy, cell_w - 2, cell_h - 2, fill, rx=2))
                    out.append(svg_text(x_cell + cell_w / 2, yy + 12, str(tok),
                                        size=9, fill=txt_fill, anchor="middle"))
                else:
                    out.append(svg_rect(x_cell + 1, yy, cell_w - 2, cell_h - 2,
                                        "#f7f7f7", rx=2, stroke="#eeeeee"))
        out.append(svg_text(gx, gy0 + 18 + stages * cell_h + 14,
                            f"latency {latency} cycles, util {tokens}/{tokens + stages - 1}"
                            f" = {tokens/(tokens + max(stages - 1, 1)):.1%}",
                            size=10, fill=TEXT2))
        return out

    cur_lat = 19
    cut_lat = 19 + chosen["extra"]
    g1 = draw_grid(40, y, f"NORM current: {len(NORM_STAGES_CUR)} stages (19 cyc)",
                   len(NORM_STAGES_CUR), NORM_STAGES_CUR, cur_lat, 16)
    g2 = draw_grid(660, y, f"NORM cut n2: {3 + chosen['extra']} stages ({cut_lat} cyc)",
                   3 + chosen["extra"],
                   NORM_STAGES_CUT[:3 + chosen["extra"]], cut_lat, 16)
    body.extend(g1)
    body.extend(g2)
    y += 10 + 18 + max(len(NORM_STAGES_CUT), 3) * 18 + 46
    body.append(svg_text(40, y,
        "Cells show slice index 0..15 moving through pipeline stages; grey cells are fill/drain.",
        size=11, fill=TEXT2))
    y += 28

    # Panel 3: scheduler + bus accounting
    body.append(svg_text(28, y, "3. Scheduler / bus / UB accounting (time-multiplexed NPU)", size=15, weight="bold"))
    y += 20
    # stacked bar measured LN cycles
    bx, bw = 260, 820
    total_bar = max(ln_cycles, 1)
    vec_w = bw * vec_total_cycles / total_bar
    ov_w = bw - vec_w
    body.append(svg_text(bx - 8, y + 15, f"CAT ln measured  {ln_cycles:,} cyc", size=11, anchor="end"))
    body.append(svg_rect(bx, y, vec_w, 22, BLUE, rx=3))
    body.append(svg_rect(bx + vec_w + 2, y, max(ov_w - 2, 0), 22, ORANGE, rx=3))
    body.append(svg_text(bx + 4, y - 4,
        f"VEC core theoretical {vec_total_cycles:,} ({100.0*vec_total_cycles/total_bar:.1f}%)",
        size=10, fill=TEXT))
    body.append(svg_text(bx + vec_w + 8, y + 15,
        f"scheduler + bus/UB/DMA + WAIT {overhead_cycles:,} ({100.0*overhead_cycles/total_bar:.1f}%)",
        size=10, fill=TEXT if ov_w > 280 else TEXT2))
    y += 36

    body.append(svg_text(bx - 8, y + 15,
        f"per row measured  {ln_per_row:.1f} cyc  ({rows_total} rows)", size=11, anchor="end"))
    row_bar_w = 820
    rv_w = row_bar_w * vec_row_cycles / max(ln_per_row, 1.0)
    body.append(svg_rect(bx, y, rv_w, 22, BLUE, rx=3))
    body.append(svg_rect(bx + rv_w + 2, y, max(row_bar_w - rv_w - 2, 0), 22, ORANGE, rx=3))
    body.append(svg_text(bx + 4, y + 15,
        f"VEC {vec_row_cycles} cyc", size=10, fill=TEXT))
    body.append(svg_text(bx + rv_w + 8, y + 15,
        f"scheduler/bus/WAIT ~{overhead_per_row:.1f} cyc", size=10, fill=TEXT))
    y += 34

    # budget sweep table
    body.append(svg_text(40, y, "Stage-budget sweep for critical NORM n2 cone:", size=12, weight="bold"))
    y += 18
    headers = ["budget ns", "n2 substages", "extra cuts", "row cyc", "delta LN cyc",
               "% of LN", "% of model"]
    xs = [40, 150, 260, 380, 490, 610, 730]
    for i, h in enumerate(headers):
        body.append(svg_text(xs[i], y, h, size=10, weight="bold", fill=TEXT))
    y += 6
    body.append(svg_line(40, y, 850, y, GRID, width=1))
    y += 15
    for row in sweep:
        hi = (abs(row["budget"] - chosen["budget"]) < 1e-9)
        if hi:
            body.append(svg_rect(34, y - 12, 840, 18, "#eef6ff", rx=3))
        vals = [f"{row['budget']:.1f}", str(row["n2_stages"]), f"+{row['extra']}",
                str(row["row_cycles"]), f"+{row['delta_ln']}",
                f"{row['pct_ln']:.2f}%", f"{row['pct_model']:.3f}%"]
        for i, v in enumerate(vals):
            body.append(svg_text(xs[i], y, v, size=10,
                                 weight="bold" if hi else "normal"))
        y += 17
    y += 10

    notes = [
        f"Rows: {args.ln_calls} residual_ln_ub calls x {args.tokens} tokens = {rows_total}. "
        f"VEC core per row = {vec_row_cycles} cyc (RTL-simulated: 19+18+9+19).",
        f"Bus traffic per row: qIn 8 + hRes 16 + hOut 16 + qOut 8 = 48 x 128-bit words "
        f"(+ gamma/beta 32 words per call); unchanged by pipeline cuts. "
        f"Residual ~{overhead_per_row:.1f} cyc/row is scheduler/UB/DMA/WAIT (~6.6 cyc per bus word).",
        "MAC and VEC share the scheduler and UB bus. Current microcode is single-stream: "
        "WAIT_EVT blocks during VEC compute, so extra VEC cycles add directly to model time "
        f"(+{chosen['delta_ln']} cyc for chosen cut); an interleaving scheduler could hide them.",
        f"Recommendation: split NORM n2 into {chosen['n2_stages']} sub-stages "
        f"(mult / round+beta+clamp / quant+clamp), +{chosen['extra']} cycles per row, "
        f"then rerun timing to peel the next cone.",
    ]
    for n in notes:
        lines, y = wrap_text(40, y, n, 145, size=11, fill=TEXT2, lh=16)
        body.extend(lines)
        y += 2
    y += 14

    height = int(y) + 30
    svg = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{height}" '
        f'viewBox="0 0 {W} {height}">',
        f'<rect width="{W}" height="{height}" fill="{SURFACE}"/>',
        f'<title>LayerNorm pipeline cut analysis</title>',
    ]
    svg.extend(body)
    svg.append("</svg>")
    out_svg = Path(args.out_svg)
    out_svg.parent.mkdir(parents=True, exist_ok=True)
    out_svg.write_text("\n".join(svg), encoding="utf-8")

    # console summary
    print(f"cones: {len(cones)}; critical {crit['cone']} {crit_delay:.3f} ns; "
          f"budget {args.stage_budget:.1f} -> n2 sub-stages {chosen['n2_stages']}, "
          f"extra +{chosen['extra']}/row, delta LN +{chosen['delta_ln']} cyc")
    print(f"LN measured {ln_cycles}, VEC core {vec_total_cycles}, "
          f"scheduler/bus/WAIT {overhead_cycles}, rows {rows_total}, per-row {ln_per_row:.1f}")
    for c in cones[:10]:
        print(f"  {c['cone']}: delay {c['delay']:.3f}ns logic {c['logic']:.3f} "
              f"route {c['route']:.3f} slack {c['slack']:.3f} stages {c['stages']}")
    print(f"wrote {csv_path} and {out_svg}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--timing", default="../eda_npu_timing/timing_top100.rpt")
    ap.add_argument("--run-log", default="bench/real/run.log")
    ap.add_argument("--out-svg", default="docs/ln_pipeline_space_time.svg")
    ap.add_argument("--out-csv", default="docs/ln_cone_delay.csv")
    ap.add_argument("--clock-ns", type=float, default=6.667)
    ap.add_argument("--stage-budget", type=float, default=6.0)
    ap.add_argument("--ln-calls", type=int, default=4)
    ap.add_argument("--tokens", type=int, default=12)
    args = ap.parse_args()
    build_report(args)


if __name__ == "__main__":
    main()
