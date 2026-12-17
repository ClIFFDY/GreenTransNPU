#!/usr/bin/env python3
"""Render an actual-simulation NPU resource space-time SVG from TR trace lines.

Default window: TinyBERT WAIT_YIELD round-robin softmax, cycles 2941720-2941919
(200 cycles): TASK_END, TASK_START slot refill, WAIT_YIELD yields and round-robin slot rotation.

Trace fields (soc_vtop.v, 55 comma-separated fields after "TR "):
 0 cycle, 1 sched_pc, 2 sched_running, 3 sched_dec_op,
 4 dec_is_dma, 5 dec_is_wait, 6 wait_hit, 7 dma_busy, 8 dma_fire,
 9 uop_op, 10 dma_state, 11 fab_req_valid, 12 fab_req_ready, 13 fab_we,
 14 fab_addr, 15 ub_req_valid, 16 ub_req_ready, 17 ub_we, 18 ub_addr,
 19 mac_ctrl_state, 20 mac_arr_rst, 21 mac_issue_cnt, 22 mac_kchunks,
 23 mac_last_block, 24 mac_arr_cnt, 25 mac_arr_chunk, 26 mac_arr_issue_en,
 27 mac_arr_v1, 28 mac_arr_block_done, 29 post_state, 30 post_sb,
 31 post_que_vld, 32 post_pull_done, 33 post_out_valid, 34 mac_irq,
 35 vec_ctrl_state, 36 vec_ctrl_op, 37 ln_phase, 38 ln_cnt,
 39 softmax_state, 40 vec_irq, 41 axi_dma_state, 42 hp_arvalid,
 43 hp_awvalid, 44 hp_wvalid, 45 hp_rvalid, 46 cpu_gp_busy,
 47 vec_u_ctrl_state, 48 cur_task, 49 task_ready, 50 task_free,
 51 task_running, 52 task_waiting, 53 task_switch_en, 54 switch_target
"""
import argparse
from xml.sax.saxutils import escape

# Validated categorical palette (light mode, fixed order).
PALETTE = [
    "#257de0",  # blue    - scheduler ucode
    "#f47230",  # orange  - scheduler DMA
    "#00b894",  # aqua    - fabric bus
    "#f2a600",  # yellow  - UB port
    "#ee7fac",  # magenta - MAC array
    "#008a17",  # green   - MAC postproc
    "#6a4ce2",  # violet  - VEC
    "#ec4647",  # red     - AXI HP
]
CPU_COLOR = "#8a8f98"
INK = "#191919"
INK2 = "#666666"
IDLE_BG = "#f5f6f7"
GRID_MINOR = "#eef0f2"
GRID_MAJOR = "#e0e3e6"
FONT = "system-ui, -apple-system, 'Segoe UI', 'Microsoft YaHei', sans-serif"

DMA_STATE = {
    0: "IDLE", 1: "D128_RREQ", 2: "D128_RWAIT", 3: "D128_WREQ",
    4: "REG_W", 5: "D32_RREQ", 6: "D32_RWAIT", 7: "D32_W",
    8: "D32_DEV_REQ", 9: "D32_DEV_WAIT", 10: "D32_MEM_W",
    11: "P4_RREQ", 12: "P4_RWAIT", 13: "P4_OUT", 14: "D32_SCAT_W",
}
SF_PHASE = {1: "MAX", 2: "EXP", 3: "RECIP", 4: "OUT", 5: "DONE"}
LN_PHASE = {1: "PREP", 2: "VAR", 3: "RSQRT", 4: "NORM"}


def load_trace(path, start, end):
    rows = {}
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            if not line.startswith("TR "):
                continue
            parts = line[3:].strip().split(",")
            if len(parts) < 48:
                continue
            try:
                r = [int(x) for x in parts]
            except ValueError:
                continue
            if start <= r[0] < end:
                rows[r[0]] = r
    missing = [c for c in range(start, end) if c not in rows]
    if missing:
        raise SystemExit(
            "trace missing cycles: %d..%d (%d missing)" %
            (missing[0], missing[-1], len(missing))
        )
    return rows


def runs(start, end, rows, fn):
    out = []
    for c in range(start, end):
        k = fn(rows[c], c)
        if out and out[-1][2] == k:
            out[-1][1] = c + 1
        else:
            out.append([c, c + 1, k])
    return out


def esc(s):
    return escape(str(s))


def rng(a, b_excl):
    return "%d–%d" % (a, b_excl - 1)


def rect(x, y, w, h, fill, rx=2.0, opacity=None, stroke=None, sw=None):
    if w <= 0:
        return ""
    attrs = [
        'x="%.2f"' % x, 'y="%.2f"' % y,
        'width="%.2f"' % w, 'height="%.2f"' % h,
        'rx="%.2f"' % rx, 'fill="%s"' % fill,
    ]
    if opacity is not None:
        attrs.append('opacity="%s"' % opacity)
    if stroke:
        attrs.append('stroke="%s" stroke-width="%s"' % (stroke, sw or 0.8))
    return "<rect " + " ".join(attrs) + "/>"


def text(x, y, s, size=11, fill=INK, weight="400", anchor="start",
         extra=""):
    return (
        '<text x="%.2f" y="%.2f" font-family="%s" font-size="%s" '
        'font-weight="%s" fill="%s" text-anchor="%s"%s>%s</text>'
        % (x, y, FONT, size, weight, fill, anchor, extra, esc(s))
    )


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--trace", default="bench/real/trace_softmax.log")
    ap.add_argument("--start", type=int, default=2941720)
    ap.add_argument("--end", type=int, default=2941920)
    ap.add_argument("--out", default="docs/npu_real_trace_space_time.svg")
    args = ap.parse_args()

    S, E = args.start, args.end
    N = E - S
    rows = load_trace(args.trace, S, E)

    W = 1720
    PLOT_X0 = 220.0
    PLOT_X1 = 1680.0
    PLOT_W = PLOT_X1 - PLOT_X0
    PX = PLOT_W / float(N)

    def X(c):
        return PLOT_X0 + (c - S) * PX

    STAGE_Y = 114.0
    STAGE_H = 28.0
    CHART_TOP = 158.0
    LANE_H = 29.0
    LANE_GAP = 7.0
    LANE_ROW = LANE_H + LANE_GAP
    NLANES = 10
    CHART_BOTTOM = CHART_TOP + NLANES * LANE_ROW - LANE_GAP

    # ---------------- statistics ----------------
    fabric_busy = sum(1 for c in range(S, E) if rows[c][11])
    ub_busy = sum(1 for c in range(S, E) if rows[c][15])
    mac_busy = sum(1 for c in range(S, E) if rows[c][19] != 0)
    post_busy = sum(1 for c in range(S, E)
                    if rows[c][29] != 0 or rows[c][32] or rows[c][33])
    vec_run = sum(1 for c in range(S, E) if rows[c][35] == 1)
    vec_done = sum(1 for c in range(S, E) if rows[c][35] == 2)
    vec_irq = sum(1 for c in range(S, E) if rows[c][40])
    hp_busy = sum(1 for c in range(S, E)
                  if rows[c][42] or rows[c][43] or rows[c][44] or rows[c][45])
    axi_dma_busy = sum(1 for c in range(S, E) if rows[c][41] != 0)
    cpu_busy = sum(1 for c in range(S, E) if rows[c][46])
    task_disp_cycles = sum(1 for c in range(S, E) if rows[c][48] == 0)
    task_work_cycles = N - task_disp_cycles
    task_switches = sum(1 for c in range(S, E) if len(rows[c]) > 53 and rows[c][53])
    task_starts = sum(1 for c in range(S, E)
                      if len(rows[c]) > 48 and rows[c][48] == 0 and rows[c][3] == 30)
    task_ends = sum(1 for c in range(S, E)
                    if len(rows[c]) > 48 and rows[c][48] != 0 and rows[c][3] == 29)

    task_runs = runs(S, E, rows, lambda r, c: r[48] if len(r) > 48 else 0)
    task_bands = [(a, b, k) for a, b, k in task_runs]
    task_starts = sum(1 for c in range(S, E)
                      if len(rows[c]) > 48 and rows[c][48] == 0 and rows[c][3] == 30)
    task_ends = sum(1 for c in range(S, E)
                    if len(rows[c]) > 48 and rows[c][48] != 0 and rows[c][3] == 29)

    task_end_cycs = [c for c in range(S, E)
                     if len(rows[c]) > 48 and rows[c][48] != 0 and rows[c][3] == 29]
    task_start_cycs = [c for c in range(S, E)
                       if len(rows[c]) > 48 and rows[c][48] == 0 and rows[c][3] == 30]
    if task_end_cycs:
        seg1_end = task_end_cycs[0] + 1
    else:
        seg1_end = S + N // 3
    if task_start_cycs:
        seg2_end = E
        for c in range(task_start_cycs[0] + 1, E):
            if len(rows[c]) > 48 and rows[c][48] != 0:
                seg2_end = c
                break
    else:
        seg2_end = S + 2 * N // 3
    if seg2_end <= seg1_end:
        seg2_end = min(E, seg1_end + 40)

    # ---------------- lane construction ----------------
    # Each lane item: (a, b_excl, fill, label, ink, font_size)
    lanes = []

    # 1) Scheduler ucode (dispatcher + softmax task blocks)
    def sched_kind(r, c):
        if not r[2]:
            return None
        op = r[3]
        cur = r[48] if len(r) > 48 else 0
        if op == 0:
            return None
        if cur == 0:
            if op == 30:
                return "task_start"
            if op == 27:
                return "dispatch"
            if op == 25:
                return "task_status"
            if op == 24:
                return "jal"
            if op in (18, 19, 20):
                return "branch"
            if op == 3:
                return "cfg"
            return "dalu"
        if op == 28:
            return "wait_yield"
        if op == 26:
            return "yield_inst"
        if op == 25:
            return "task_csr"
        if op == 4:
            return "wait"
        if op == 1:
            return "dma128"
        if op == 3:
            return "regw"
        if op == 29:
            return "task_end"
        if op in (18, 19, 20):
            return "branch"
        if op in (7, 8, 10, 13):
            return "addi"
        return "task_alu"

    sched_items = []
    for a, b, k in runs(S, E, rows, sched_kind):
        if k is None:
            continue
        if k == "task_start":
            fill, lab, ink = "#f2a600", "TASK_START", "#0b0b0b"
        elif k == "dispatch":
            fill, lab, ink = "#d95a1e", "DISPATCH", "#ffffff"
        elif k == "task_end":
            fill, lab, ink = "#b34712", "TASK_END", "#ffffff"
        elif k == "task_status":
            fill, lab, ink = "#fbd0b6", "TASK_STATUS", "#0b0b0b"
        elif k == "wait_yield":
            fill, lab, ink = "#f2a600", "WAIT_YIELD", "#0b0b0b"
        elif k == "yield_inst":
            fill, lab, ink = "#f2a600", "YIELD", "#0b0b0b"
        elif k == "task_csr":
            fill, lab, ink = "#fbd0b6", "EVT/TOKEN", "#0b0b0b"
        elif k == "wait":
            fill, lab, ink = PALETTE[0], "WAIT_YIELD 等 IRQ", "#ffffff"
        elif k == "dma128":
            fill, lab, ink = "#6aa9f0", "DMA128", "#0b0b0b"
        elif k == "regw":
            fill, lab, ink = "#9dc8f7", "REG_W", "#0b0b0b"
        elif k == "cfg":
            fill, lab, ink = "#9dc8f7", "CFG", "#0b0b0b"
        elif k == "addi":
            fill, lab, ink = "#cce3fd", "", "#191919"
        elif k == "branch":
            fill, lab, ink = "#9dc8f7", "", "#191919"
        elif k == "jal" or k == "dalu" or k == "task_alu":
            fill, lab, ink = "#cce3fd", "", "#191919"
        else:
            fill, lab, ink = "#cce3fd", "", "#191919"
        wpx = (b - a) * PX
        fs = 9.5 if k in ("wait", "task_start", "dispatch", "task_end", "wait_yield", "yield_inst") else 7.6
        if not lab or wpx < 20:
            lab = ""
        sched_items.append((a, b, fill, lab, ink, fs))
    lanes.append({
        "name": "调度器 µcode", "sub": "WAIT_YIELD 协作让出 · TASK_START 装槽 · round-robin",
        "color": PALETTE[0], "items": sched_items,
    })

    # 1b) Task context / slot occupancy
    task_items = []
    task_colors = {0: "#1b5fb0", 1: "#4a8fe7", 2: "#7db3f0", 3: "#b3d4fb"}
    for a, b, k in task_runs:
        if k == 0:
            lab = "dispatcher (task0)"
            ink = "#ffffff"
        else:
            lab = "slot%d · worker task" % k
            ink = "#0b0b0b" if k == 1 else "#191919"
        wpx = (b - a) * PX
        if wpx < 28:
            lab = ""
        task_items.append((a, b, task_colors.get(k, "#dbeafe"), lab, ink, 9.0))
    lanes.append({
        "name": "任务上下文", "sub": "cur_task · 切换 %d 次 · round-robin slot1/2/3" % task_switches,
        "color": "#4a8fe7", "items": task_items,
    })

    # 2) Scheduler DMA FSM
    def dma_fill(k):
        return {
            1: "#f47230",  # D128_RREQ (读 UB)
            2: "#fbd0b6",  # D128_RWAIT
            3: "#d95a1e",  # D128_WREQ (写目的)
            4: "#f8a06b",  # REG_W
        }.get(k, "#fbd0b6")

    dma_items = []
    for a, b, k in runs(S, E, rows, lambda r, c: r[10]):
        if k == 0:
            continue
        dma_items.append((a, b, dma_fill(k), "", "#0b0b0b", 8.0))
    lanes.append({
        "name": "调度 DMA", "sub": "DMA128 载入/写回 + REG_W 启动 VEC",
        "color": PALETTE[1], "items": dma_items,
    })

    # 3) Fabric bus (only req_valid cycles drawn)
    fab_items = []
    for a, b, k in runs(S, E, rows, lambda r, c: bool(r[11])):
        if not k:
            continue
        fab_items.append((a, b, PALETTE[2], "", "#0b0b0b", 8.0))
    lanes.append({
        "name": "NPU Fabric 总线", "sub": "req_valid %d/%d 拍" % (fabric_busy, N),
        "color": PALETTE[2], "items": fab_items,
    })

    # 4) UB port
    ub_items = []
    for a, b, k in runs(S, E, rows, lambda r, c: bool(r[15])):
        if not k:
            continue
        ub_items.append((a, b, PALETTE[3], "", "#0b0b0b", 8.0))
    lanes.append({
        "name": "UB 端口", "sub": "softmax 行读/写 (%d/%d)" % (ub_busy, N),
        "color": PALETTE[3], "items": ub_items,
    })

    # 5) MAC array / ctrl
    mac_items = []
    for a, b, k in runs(S, E, rows, lambda r, c: r[19]):
        if k == 0:
            continue
        fill = "#ee7fac" if k == 1 else "#fbe3ee"
        mac_items.append((a, b, fill, "", "#0b0b0b", 8.0))
    lanes.append({
        "name": "MAC 阵列 / 控制", "sub": "idle %d/%d（本窗口无 GEMM）" % (
            N - mac_busy, N),
        "color": PALETTE[4], "items": mac_items,
        "full_idle_note": "空闲 %d/%d 拍（本窗口无 MAC 任务，MAC 让给 VEC 时分复用）" % (
            N - mac_busy, N),
    })

    # 6) MAC postproc
    post_items = []
    for a, b, k in runs(S, E, rows, lambda r, c: r[29] != 0 or r[32] or r[33]):
        if not k:
            continue
        post_items.append((a, b, PALETTE[5], "", "#ffffff", 8.0))
    lanes.append({
        "name": "MAC 后处理", "sub": "idle %d/%d" % (N - post_busy, N),
        "color": PALETTE[5], "items": post_items,
        "full_idle_note": "空闲 %d/%d 拍（无后处理任务）" % (N - post_busy, N),
    })

    # 7) VEC (softmax phases / LN phases / DONE-IRQ)
    def vec_kind(r, c):
        cs = r[35]
        if cs == 2:
            return "IRQ"
        if cs != 1:
            return None
        if r[36] == 1:  # softmax
            sf = r[39]
            if sf in SF_PHASE:
                return SF_PHASE[sf]
            prev = rows.get(c - 1)
            if prev is not None and prev[35] == 1 and prev[36] == 1 and prev[39] == 0:
                return "FINISH"
            return "SETUP"
        if r[36] == 0:  # layernorm
            return LN_PHASE.get(r[37], "LN")
        return "OTHER"

    vec_items = []
    for a, b, k in runs(S, E, rows, vec_kind):
        if k is None:
            continue
        wpx = (b - a) * PX
        if k in ("MAX", "EXP", "RECIP", "OUT"):
            fill = PALETTE[6]
            if b == E and (b - a) < 10:
                lab = k
            else:
                lab = "%s %d拍" % (k, b - a)
            ink = "#ffffff"
            fs = 9.5 if wpx > 55 else 8.0
        elif k in ("SETUP", "FINISH"):
            fill = "#b9a9f4"
            lab = ""
            ink = "#191919"
            fs = 7.5
        elif k == "DONE":
            fill = "#4a2fc0"
            lab = ""
            ink = "#ffffff"
            fs = 7.5
        elif k == "IRQ":
            fill = "#3f269f"
            lab = "IRQ" if wpx >= 24 else ""
            ink = "#ffffff"
            fs = 7.5
        elif k in LN_PHASE.values():
            fill = PALETTE[6]
            lab = "%s %d拍" % (k, b - a)
            ink = "#ffffff"
            fs = 9.0
        else:
            fill = PALETTE[6]
            lab = ""
            ink = "#ffffff"
            fs = 8.0
        vec_items.append((a, b, fill, lab, ink, fs))
    lanes.append({
        "name": "VEC 单元", "sub": "softmax op=1 · RUN %d/%d 拍 (%0.0f%%)" % (
            vec_run, N, 100.0 * vec_run / N),
        "color": PALETTE[6], "items": vec_items,
    })

    # 8) AXI HP
    hp_items = []
    for a, b, k in runs(S, E, rows, lambda r, c: bool(
            r[42] or r[43] or r[44] or r[45] or r[41] != 0)):
        if not k:
            continue
        hp_items.append((a, b, PALETTE[7], "", "#ffffff", 8.0))
    lanes.append({
        "name": "AXI HP (DDR DMA)", "sub": "idle %d/%d (0 tx)" % (N - hp_busy, N),
        "color": PALETTE[7], "items": hp_items,
        "full_idle_note": "空闲 %d/%d 拍（AR/AW/W/R 均为 0 拍）" % (N - hp_busy, N),
    })

    # 9) CPU / GP AXI polling
    cpu_items = []
    for a, b, k in runs(S, E, rows, lambda r, c: bool(r[46])):
        if not k:
            continue
        cpu_items.append((a, b, CPU_COLOR, "", "#ffffff", 8.0))
    lanes.append({
        "name": "CPU / GP AXI", "sub": "控制面轮询 %d/%d 拍" % (cpu_busy, N),
        "color": CPU_COLOR, "items": cpu_items,
    })

    # ---------------- table ----------------
    table_rows = [
        ("调度器 µcode", rng(S, seg1_end), str(seg1_end - S),
         "slot3 WAIT_YIELD 让出（1722）→ dispatcher 1723–1779 轮询 TASK_STATUS/选 READY → 1780 DISPATCH slot1 → slot1 1789 执行 TASK_END 释放槽位"),
        ("调度器 µcode", rng(seg1_end, seg2_end), str(seg2_end - seg1_end),
         "dispatcher：TASK_STATUS 见 slot1 FREE → 1806 TASK_START 把队列下一任务装入 slot1（入口 (id+6)<<6）→ 重读 READY 位图 → 1842 DISPATCH slot2（round-robin 轮转）"),
        ("调度器 µcode", rng(seg2_end, E), str(E - seg2_end),
         "slot2 WAIT_YIELD 让出（1847）→ dispatcher 轮询 → 选 slot1 → slot1 WAIT_YIELD 让出（1900）→ dispatcher 继续；WAIT_YIELD 不阻塞整个调度器"),
        ("任务上下文", rng(S, seg1_end), str(seg1_end - S),
         "cur_task=3（3 拍）→ 0 dispatcher（58 拍）→ 1（9 拍）；switch 2 次；TASK_END 后 slot1 FREE"),
        ("任务上下文", rng(seg1_end, seg2_end), str(seg2_end - seg1_end),
         "cur_task=0（dispatcher）；TASK_START 在 1806 重新分配空闲槽位，之后 DISPATCH 切到 slot2"),
        ("任务上下文", rng(seg2_end, E), str(E - seg2_end),
         "cur_task=2 → 0 → 1 → 0 多次切换；round-robin 在 slot1/2/3 之间选择，任务在 WAIT_YIELD 后恢复"),
        ("调度 DMA", "2941784–2941786", "3",
         "DMA128 写回：1784 D128_RREQ 读 VEC Q_OUT 0x21480 → 1785 RWAIT → 1786 D128_WREQ 写 UB 0x4160"),
        ("调度 DMA", "2941846–2941850", "4",
         "DMA128 载入 + REG_W：1846–1848 读 UB 0x4060 → 写 VEC Q_IN 0x21000；1850 REG_W 写 VEC CTRL 0x21510 启动 softmax"),
        ("Fabric 总线", rng(S, E), str(fabric_busy),
         "%d 拍 req_valid：DMA128 写回/载入 + REG_W 写 VEC CTRL；其余拍空闲" % fabric_busy),
        ("UB 端口", "2941786 / 2941846", "2",
         "2 拍 128-bit UB 访问：1786 写回 softmax 结果到 UB 0x4160；1846 读 UB 0x4060 送入 VEC Q_IN"),
        ("VEC 单元", "2941720–2941784", "65",
         "前一行 softmax 尾段：RECIP 最后 1 拍(1720) → OUT 1721–1732(12) → DONE 1733(1) → 收尾 1734(1) → IRQ/ctrl_state=2 1735–1784(50 拍，等待 DMA128 写回取走结果)"),
        ("VEC 单元", "2941851–2941919", "69",
         "新行 softmax：启动 1851(1) → MAX 1852–1863(12) → EXP 1864–1875(12) → RECIP 1876–1896(21) → OUT 1897–1908(12) → DONE 1909(1) → 收尾 1910(1) → IRQ 1911–1919(9 拍，窗口截断)"),
        ("MAC 阵列/控制", rng(S, E), str(N),
         "全程空闲：mac ctrl_state=0（本窗口无 GEMM；VEC 时段 MAC 让出）"),
        ("MAC 后处理", rng(S, E), str(N),
         "全程空闲：post_state=0、out_valid=0"),
        ("AXI HP / AXI DMA", rng(S, E), str(N),
         "全程空闲：hp_arvalid/awvalid/wvalid/rvalid=0、axi_dma.state=0；无 DDR 交互"),
        ("CPU / GP AXI", rng(S, E), str(cpu_busy),
         "CPU 控制面轮询 %d 拍（11 段 ×7 拍，周期约 19 拍；首段窗口截断为 4 拍）" % cpu_busy),
    ]

    ROW_H = 19.0
    TABLE_TITLE_Y = CHART_BOTTOM + 82.0
    TABLE_HEAD_Y = TABLE_TITLE_Y + 20.0
    TABLE_TOP = TABLE_HEAD_Y + 12.0
    TABLE_BOTTOM = TABLE_TOP + len(table_rows) * ROW_H
    H = int(TABLE_BOTTOM + 66)

    # ---------------- SVG ----------------
    svg = []
    svg.append(
        '<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" '
        'viewBox="0 0 %d %d" role="img" aria-labelledby="chart-title chart-desc">'
        % (W, H, W, H)
    )
    svg.append(
        '<title id="chart-title">GreenTransNPU 实际 TinyBERT Softmax + 任务调度资源时空图</title>'
    )
    svg.append(
        '<desc id="chart-desc">真实 Verilator TinyBERT 仿真窗口 %d–%d（%d 拍）：'
        '任务块 softmax（dispatcher + 6 任务队列 + 3 工作槽位）；展示 cur_task 切换、'
        'TASK_START/DISPATCH、Scheduler DMA、Fabric、UB、VEC softmax 相位与 CPU/GP 活动。</desc>'
        % (S, E - 1, N)
    )
    svg.append('<rect x="0" y="0" width="%d" height="%d" fill="#ffffff"/>' % (W, H))

    svg.append(text(40, 34,
                    "GreenTransNPU 实际 TinyBERT 仿真：NPU 资源时空图（WAIT_YIELD 任务调度窗口，200 拍）",
                    20.5, INK, "700"))
    svg.append(text(40, 57,
                    "数据源：Verilator 真实仿真逐拍 TR trace（soc_vtop.v）；窗口 %d–%d（%d 拍）；"
                    "softmax 任务块 + WAIT_YIELD 协作让出，VEC RUN %d/%d 拍（%0.0f%%）；cur_task 切换 %d 次。"
                    % (S, E - 1, N, vec_run, N, 100.0 * vec_run / N, task_switches),
                    11.2, INK2))

    # KPI tiles top-right
    kpis = [
        ("%d / %d" % (vec_run, N), "VEC softmax RUN (%0.0f%%)" % (100.0 * vec_run / N)),
        ("%d 拍 / %d 拍" % (seg1_end - S, seg2_end - seg1_end), "任务尾段 / dispatcher 调度"),
        ("%d / %d" % (fabric_busy, N), "Fabric req_valid 拍"),
        ("%d 次 / %d 次" % (task_switches, task_starts), "任务切换 / TASK_START"),
        ("%d tx" % hp_busy, "AXI HP 事务"),
    ]
    KPI_W = 128.0
    KPI_GAP = 7.0
    kpi_x0 = PLOT_X1 - (len(kpis) * KPI_W + (len(kpis) - 1) * KPI_GAP)
    for i, (val, lab) in enumerate(kpis):
        kx = kpi_x0 + i * (KPI_W + KPI_GAP)
        svg.append(rect(kx, 16, KPI_W, 46, "#f5f6f7", 6))
        svg.append(text(kx + 10, 37, val, 13.0, INK, "700"))
        svg.append(text(kx + 10, 53, lab, 8.4, INK2))

    svg.append(
        '<text x="40" y="82" font-family="%s" font-size="11.0" fill="%s">'
        '<tspan font-weight="700">窗口结构：</tspan>'
        'WAIT_YIELD 尾段 + DISPATCH + TASK_END %d–%d（%d 拍） + dispatcher/TASK_START %d–%d（%d 拍）'
        ' + round-robin 多槽位 WAIT_YIELD 切换 %d–%d（%d 拍）；任务通过 EVT bit5 软件 token 串行化 VEC 访问。'
        '</text>' % (FONT, INK, S, seg1_end - 1, seg1_end - S,
                      seg1_end, seg2_end - 1, seg2_end - seg1_end,
                      seg2_end, E - 1, E - seg2_end)
    )
    svg.append(text(40, 100,
                    "读图：横轴为绝对拍，纵轴每行一个单元；色块=该单元忙，浅灰=空闲；"
                    "VEC 行按 softmax 相位切分（MAX/EXP/RECIP/OUT/DONE/IRQ）；Fabric 行只画 req_valid=1 的拍。",
                    10.5, INK2))

    # stage strip: task execution / dispatcher / reused slot
    stage_bands = [
        (S, seg1_end, "#f1edfd", "WAIT_YIELD → dispatcher → TASK_END（%d 拍）" % (seg1_end - S)),
        (seg1_end, seg2_end, "#fff1d6", "dispatcher：TASK_START 装槽位 → DISPATCH（%d 拍）" % (seg2_end - seg1_end)),
        (seg2_end, E, "#e8e0fb", "round-robin 多槽位 WAIT_YIELD 切换（%d 拍）" % (E - seg2_end)),
    ]
    for a, b, fill, lab in stage_bands:
        xa, xb = X(a), X(b)
        pad = 1.0 if a > S else 0.0
        svg.append(rect(xa + pad, STAGE_Y, max(1.0, xb - xa - 2 * pad),
                        STAGE_H, fill, 4))
        svg.append(text((xa + xb) / 2.0, STAGE_Y + 18, lab, 10.6, INK,
                        "600", "middle"))
    for b in (seg1_end, seg2_end):
        xb = X(b)
        svg.append(
            '<line x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f" stroke="#9ea4ab" '
            'stroke-width="0.9" stroke-dasharray="3 3" opacity="0.65"/>'
            % (xb, STAGE_Y, xb, CHART_BOTTOM)
        )

    # lane backgrounds and labels
    for i, ln in enumerate(lanes):
        ly = CHART_TOP + i * LANE_ROW
        svg.append(rect(PLOT_X0, ly, PLOT_W, LANE_H, IDLE_BG, 4))
        svg.append(rect(38, ly + 4, 5, 21, ln["color"], 1.5))
        svg.append(text(50, ly + 13, ln["name"], 11.0, INK, "700"))
        svg.append(text(50, ly + 25, ln["sub"], 8.8, INK2))

    # grid: minor 5 cycles, major 20 cycles
    first_minor = ((S + 4) // 5) * 5
    for c in range(first_minor, E, 5):
        xg = X(c)
        major = (c % 20 == 0)
        svg.append(
            '<line x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f" stroke="%s" '
            'stroke-width="%s"/>' % (
                xg, CHART_TOP, xg, CHART_BOTTOM,
                GRID_MAJOR if major else GRID_MINOR,
                "0.8" if major else "0.5")
        )

    axis_y = CHART_BOTTOM
    for c in range(first_minor, E, 5):
        xg = X(c)
        if c % 20 == 0:
            svg.append(
                '<line x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f" stroke="#c2c2c2" '
                'stroke-width="1"/>' % (xg, axis_y, xg, axis_y + 5)
            )
            svg.append(text(xg, axis_y + 18, str(c), 10.2, INK2, "400",
                            "middle",
                            extra=' style="font-variant-numeric: tabular-nums"'))
        else:
            svg.append(
                '<line x1="%.2f" y1="%.2f" x2="%.2f" y2="%.2f" stroke="#d7dade" '
                'stroke-width="0.7"/>' % (xg, axis_y, xg, axis_y + 2.5)
            )
    svg.append(text(PLOT_X0, axis_y + 34, "周期（绝对拍 cycle）", 10.5, INK2))
    svg.append(text(PLOT_X1, axis_y + 34, "每大格 20 拍，小格 5 拍", 10.0,
                    INK2, "400", "end"))

    # draw lanes
    for i, ln in enumerate(lanes):
        ly = CHART_TOP + i * LANE_ROW
        ly_mid = ly + LANE_H / 2.0
        for a, b, fill, lab, ink, fs in ln["items"]:
            xa, xb = X(a), X(b)
            w = xb - xa
            if w <= 0:
                continue
            inset = 0.35 if w > 4.0 else 0.0
            svg.append(rect(xa + inset, ly + 1.5, max(1.0, w - 2 * inset),
                            LANE_H - 3.0, fill, 3.0 if w > 10 else 1.0,
                            stroke="#ffffff", sw=0.7))
            if lab and w >= 16:
                svg.append(text((xa + xb) / 2.0, ly_mid + fs * 0.34, lab,
                                fs, ink, "600", "middle"))
        if "full_idle_note" in ln:
            svg.append(text((PLOT_X0 + PLOT_X1) / 2.0, ly_mid + 3.5,
                            ln["full_idle_note"], 10.5, "#7b8188", "500",
                            "middle"))

    # table
    svg.append(text(40, TABLE_TITLE_Y,
                    "各区间的实际信号活动（TR trace 逐拍合并；Fabric 地址为 20-bit 字节地址）",
                    13.0, INK, "700"))
    svg.append(rect(40, TABLE_HEAD_Y - 9, PLOT_X1 - 40, 20, "#f0f2f4", 4))
    svg.append(text(50, TABLE_HEAD_Y + 5, "模块", 10.2, INK, "700"))
    svg.append(text(170, TABLE_HEAD_Y + 5, "周期区间（含首尾）", 10.2, INK, "700"))
    svg.append(text(385, TABLE_HEAD_Y + 5, "拍数", 10.2, INK, "700", "end"))
    svg.append(text(403, TABLE_HEAD_Y + 5, "在做什么（来自逐拍 trace 字段）", 10.2, INK, "700"))

    mod_swatch = {
        "调度器 µcode": PALETTE[0],
        "任务上下文": "#4a8fe7",
        "调度 DMA": PALETTE[1],
        "Fabric 总线": PALETTE[2],
        "UB 端口": PALETTE[3],
        "MAC 阵列/控制": PALETTE[4],
        "MAC 后处理": PALETTE[5],
        "VEC 单元": PALETTE[6],
        "AXI HP / AXI DMA": PALETTE[7],
        "CPU / GP AXI": CPU_COLOR,
    }
    for idx, (mod, cyc, dur, desc) in enumerate(table_rows):
        ry = TABLE_TOP + idx * ROW_H
        if idx % 2 == 1:
            svg.append(rect(40, ry, PLOT_X1 - 40, ROW_H, "#fafbfc", 0))
        sw = mod_swatch.get(mod, "#8a8f98")
        svg.append(rect(46, ry + 5.5, 5.5, 8.5, sw, 1.2))
        svg.append(
            '<line x1="40" y1="%.2f" x2="%.2f" y2="%.2f" stroke="#eceef1" '
            'stroke-width="0.6"/>' % (ry + ROW_H, PLOT_X1, ry + ROW_H)
        )
        svg.append(text(56, ry + 13.5, mod, 9.8, INK, "600"))
        svg.append(text(170, ry + 13.5, cyc, 9.8, INK, "400",
                        extra=' style="font-variant-numeric: tabular-nums"'))
        svg.append(text(385, ry + 13.5, dur, 9.8, INK, "600", "end"))
        svg.append(text(403, ry + 13.5, desc, 9.8, "#2b2f33", "400"))

    fy = TABLE_BOTTOM + 26
    svg.append(text(40, fy,
                    "统计：VEC RUN %d/%d 拍（%0.1f%%）· VEC DONE/IRQ %d 拍（irq 高 %d 拍）· "
                    "Fabric req_valid %d/%d · UB %d/%d · MAC %d/%d · AXI HP %d/%d · CPU/GP %d/%d · "
                    "task 切换 %d 次（dispatcher %d 拍 / worker %d 拍）。"
                    % (vec_run, N, 100.0 * vec_run / N, vec_done, vec_irq,
                       fabric_busy, N, ub_busy, N, mac_busy, N, hp_busy, N,
                       cpu_busy, N, task_switches, task_disp_cycles, task_work_cycles),
                    10.0, INK2))
    svg.append(text(40, fy + 17,
                    "来源：%s；由 bench/scripts/plot_trace_space_time.py 生成。全部数值取自仿真 trace，"
                    "未使用估算模型。" % args.trace, 9.5, "#8a8f98"))

    svg.append("</svg>")
    with open(args.out, "w", encoding="utf-8") as f:
        f.write("\n".join(svg))
    print("wrote", args.out, "H=", H, "vec_run", vec_run, "fab", fabric_busy,
          "ub", ub_busy, "cpu", cpu_busy)


if __name__ == "__main__":
    main()
