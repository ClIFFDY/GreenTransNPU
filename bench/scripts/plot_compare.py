#!/usr/bin/env python3
"""Paired bar chart: baseline vs current encoder benchmark logs (shows speedup)."""
import sys, re

base_path = sys.argv[1] if len(sys.argv) > 1 else 'build/run_baseline.log'
cur_path = sys.argv[2] if len(sys.argv) > 2 else 'build/run.log'
out_path = sys.argv[3] if len(sys.argv) > 3 else 'build/bars_compare.svg'

def parse(path):
    stages, cats, info = {}, {}, {}
    for line in open(path, encoding='utf-8', errors='ignore'):
        m = re.match(r'STAGE\s+(\S+)\s+(-?\d+)', line)
        if m:
            stages[m.group(1)] = int(m.group(2)); continue
        m = re.match(r'CAT\s+(\S+)\s+(-?\d+)', line)
        if m:
            cats[m.group(1)] = int(m.group(2)); continue
        m = re.match(r'(TILES|HW \w+)\s+(-?\d+)', line)
        if m:
            info[m.group(1)] = int(m.group(2))
    total = stages.get('total', 0) - stages.get('init', 0)
    items = {}
    def add(name, val, unit, phase):
        items[name] = [val, unit, phase]
    add('打包 A/B 成 32 位字', cats.get('pack', 0), 'CPU', '预处理')
    add('AXI-Lite 写 A/B buffer', cats.get('bus_w', 0), '总线', '预处理')
    add('GEMM 执行 (start + poll)', cats.get('poll', 0), 'NPU', '运算')
    add('AXI-Lite 读 C 结果', cats.get('bus_r', 0), '总线', '后处理')
    add('Softmax', stages.get('softmax', 0), 'CPU', '后处理')
    add('LayerNorm x2', stages.get('layernorm1', 0) + stages.get('layernorm2', 0), 'CPU', '后处理')
    add('GELU', stages.get('gelu', 0), 'CPU', '后处理')
    used = sum(v[0] for v in items.values())
    add('量化 / 残差 / 循环控制', total - used, 'CPU', '后处理')
    return stages, items, info, total

bs, bi, binfo, btot = parse(base_path)
cs, ci, cinfo, ctot = parse(cur_path)

unit_color = {'CPU': '#3b82f6', '总线': '#f59e0b', 'NPU': '#10b981'}

def make_cat_panel(y0):
    width, left, right, bar_h, gap = 980, 330, 190, 15, 9
    plotw = width - left - right
    names = sorted(bi.keys(), key=lambda n: -(bi[n][0]))
    maxv = max([max(bi[n][0], ci[n][0]) for n in names] + [1])
    out = ['<text x="20" y="%d" font-family="sans-serif" font-size="16" font-weight="bold" fill="#111">'
           'Baseline vs Postproc: 按执行单元/阶段分类 (不含 init)</text>' % (y0 + 20)]
    y = y0 + 40
    for n in names:
        unit, phase = bi[n][1], bi[n][2]
        bv, cv = bi[n][0], ci[n][0]
        label = '[%s·%s] %s' % (unit, phase, n)
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="12" text-anchor="end" fill="#222">%s</text>'
                   % (left - 8, y + 12, label))
        wb = max(2, int(plotw * bv / maxv))
        wc = max(2, int(plotw * cv / maxv))
        out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="3" fill="#9ca3af"/>' % (left, y, wb, bar_h))
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="11" fill="#374151">%d</text>'
                   % (left + wb + 4, y + 12, bv))
        out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="3" fill="%s"/>'
                   % (left, y + bar_h + 3, wc, bar_h, unit_color[unit]))
        ratio = (bv / cv) if cv else 0.0
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="11" fill="#111">%d  (x%.2f)</text>'
                   % (left + wc + 4, y + bar_h + 12, cv, ratio))
        y += 2 * bar_h + gap + 6
    # total row
    y += 4
    out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="12" text-anchor="end" font-weight="bold" fill="#111">Total</text>'
               % (left - 8, y + 12))
    wb = max(2, int(plotw * btot / maxv))
    wc = max(2, int(plotw * ctot / maxv))
    out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="3" fill="#9ca3af"/>' % (left, y, wb, bar_h))
    out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="11" fill="#374151">%d</text>' % (left + wb + 4, y + 12, btot))
    out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="3" fill="#111827"/>' % (left, y + bar_h + 3, wc, bar_h))
    out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="11" fill="#111">%d  (x%.3f)</text>'
               % (left + wc + 4, y + bar_h + 12, ctot, btot / ctot if ctot else 0))
    y += 2 * bar_h + gap + 12
    return out, y

def make_stage_panel(y0):
    width, left, right, bar_h, gap = 980, 330, 190, 15, 9
    plotw = width - left - right
    names = [k for k in cs if k in bs and k not in ('total', 'init')]
    names.sort(key=lambda n: -bs[n])
    maxv = max([max(bs[n], cs[n]) for n in names] + [1])
    out = ['<text x="20" y="%d" font-family="sans-serif" font-size="16" font-weight="bold" fill="#111">'
           'Baseline vs Postproc: 按 Encoder 阶段拆分</text>' % (y0 + 20)]
    y = y0 + 40
    for n in names:
        bv, cv = bs[n], cs[n]
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="12" text-anchor="end" fill="#222">%s</text>'
                   % (left - 8, y + 12, n))
        wb = max(2, int(plotw * bv / maxv))
        wc = max(2, int(plotw * cv / maxv))
        out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="3" fill="#9ca3af"/>' % (left, y, wb, bar_h))
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="11" fill="#374151">%d</text>' % (left + wb + 4, y + 12, bv))
        out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="3" fill="#8b5cf6"/>' % (left, y + bar_h + 3, wc, bar_h))
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="11" fill="#111">%d  (x%.2f)</text>'
                   % (left + wc + 4, y + bar_h + 12, cv, (bv / cv) if cv else 0))
        y += 2 * bar_h + gap + 6
    return out, y + 8

p1, h1 = make_cat_panel(0)
p2, h2 = make_stage_panel(h1)

W = 980
H = h2 + 72
svg = ['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">' % (W, H, W, H),
       '<rect width="100%" height="100%" fill="#ffffff"/>']
svg += p1 + p2
ly = H - 46
svg.append('<text x="20" y="%d" font-family="sans-serif" font-size="12" fill="#333">灰条 = baseline (run_baseline.log, %d cycles)；彩条/紫条 = 当前 (run.log, %d cycles)；括号 x 为加速比 = baseline/current。</text>'
           % (ly, btot, ctot))
svg.append('<text x="20" y="%d" font-family="sans-serif" font-size="12" fill="#333">颜色: 蓝=CPU, 橙=总线, 绿=NPU；Total 加速比 = %.3fx；AXI 读事务 %s -> %s，NPU 运算 %s -> %s cycles。</text>'
           % (ly + 18, btot / ctot if ctot else 0,
              binfo.get('HW axi_r', '?'), cinfo.get('HW axi_r', '?'),
              binfo.get('HW npurun', '?'), cinfo.get('HW npurun', '?')))
svg.append('</svg>')
open(out_path, 'w', encoding='utf-8').write('\n'.join(svg))
print('wrote', out_path)
print('total base=%d cur=%d speedup=%.3fx' % (btot, ctot, btot / ctot if ctot else 0))
for n in sorted(bi.keys(), key=lambda x: -bi[x][0]):
    bv, cv = bi[n][0], ci[n][0]
    print('%-26s base=%6d cur=%6d  x%.2f' % (n, bv, cv, (bv / cv) if cv else 0))
