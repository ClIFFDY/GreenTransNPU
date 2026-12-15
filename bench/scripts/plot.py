#!/usr/bin/env python3
"""Parse bench/build/run.log and draw SVG bar charts labelled by execution unit and phase."""
import sys, re

log_path = sys.argv[1] if len(sys.argv) > 1 else 'build/run.log'
out_path = sys.argv[2] if len(sys.argv) > 2 else 'build/bars.svg'

stages = {}
stage_order = []
cats = {}
info = {}
for line in open(log_path, encoding='utf-8', errors='ignore'):
    m = re.match(r'STAGE\s+(\S+)\s+(-?\d+)', line)
    if m:
        stages[m.group(1)] = int(m.group(2))
        stage_order.append(m.group(1))
        continue
    m = re.match(r'CAT\s+(\S+)\s+(-?\d+)', line)
    if m:
        cats[m.group(1)] = int(m.group(2))
        continue
    m = re.match(r'(TILES|HW \w+)\s+(-?\d+)', line)
    if m:
        info[m.group(1)] = int(m.group(2))

total_raw = stages.get('total', sum(v for k, v in stages.items() if k != 'total'))

# ---- categories: (label, cycles, unit, phase) ----
init = stages.get('init', 0)
init = 0  # init excluded from the chart (weight generation is a benchmark artifact)
total = total_raw - stages.get('init', 0)
softmax = stages.get('softmax', 0)
ln = stages.get('layernorm1', 0) + stages.get('layernorm2', 0)
gelu = stages.get('gelu', 0)
pack = cats.get('pack', 0)
bus_w = cats.get('bus_w', 0)
poll = cats.get('poll', 0)
bus_r = cats.get('bus_r', 0)
used = softmax + ln + gelu + pack + bus_w + poll + bus_r
cpu_other = total - used

cat_items = [
    ('打包 A/B 成 32 位字', pack, 'CPU', '预处理'),
    ('AXI-Lite 写 A/B buffer', bus_w, '总线', '预处理'),
    ('GEMM 执行 (start + poll)', poll, 'NPU', '运算'),
    ('AXI-Lite 读 C (16 字/tile)', bus_r, '总线', '后处理'),
    ('Softmax', softmax, 'CPU', '后处理'),
    ('LayerNorm x2', ln, 'CPU', '后处理'),
    ('GELU', gelu, 'CPU', '后处理'),
    ('量化 / 残差 / 循环控制', cpu_other, 'CPU', '后处理'),
]
cat_items.sort(key=lambda x: -x[1])

unit_color = {
    'CPU': '#3b82f6',
    '总线': '#f59e0b',
    'NPU': '#10b981',
}

# ---- stage tags ----
stage_tag = {}
for k in ['qkv', 'attn_scores', 'attn_pv', 'out_proj', 'ffn_w1', 'ffn_w2']:
    stage_tag[k] = ('GEMM (总线+NPU)', '#8b5cf6')
stage_tag['init'] = ('CPU·预处理', '#3b82f6')
for k in ['softmax', 'layernorm1', 'layernorm2', 'gelu']:
    stage_tag[k] = ('CPU·后处理', '#ef4444')

stage_items = [(k, v) for k, v in stages.items() if k != 'total' and k != 'init']
stage_items.sort(key=lambda x: -x[1])

def make_panel(title, items, y0, kind):
    width = 920
    left = 300
    right = 150
    bar_h = 24
    gap = 9
    plotw = width - left - right
    maxv = max([it[1] for it in items] + [1])
    out = []
    out.append('<text x="20" y="%d" font-family="sans-serif" font-size="16" font-weight="bold" fill="#111">%s</text>'
               % (y0 + 20, title))
    y = y0 + 38
    for it in items:
        name, val = it[0], it[1]
        if kind == 'cat':
            label = '[%s·%s] %s' % (it[2], it[3], name)
            color = unit_color[it[2]]
        else:
            tag, color = stage_tag.get(name, ('?', '#888'))
            label = '[%s] %s' % (tag, name)
        w = max(2, int(plotw * val / maxv))
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="12" text-anchor="end" fill="#222">%s</text>'
                   % (left - 8, y + 16, label))
        out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="3" fill="%s"/>' % (left, y, w, bar_h, color))
        pct = 100.0 * val / max(total, 1)
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="12" fill="#222">%d  (%.1f%%)</text>'
                   % (left + w + 6, y + 16, val, pct))
        y += bar_h + gap
    return out, y - y0 + 4

# map category labels -> (unit, phase)
name_meta = {}
for label, val, unit, phase in cat_items:
    name_meta[label] = (unit, phase)

p1, h1 = make_panel('按执行单元 / 阶段分类 (total=%d cycles)' % total, cat_items, 0, 'cat')
p2, h2 = make_panel('按 Encoder 阶段拆分', stage_items, h1, 'stage')

W = 920
H = h1 + h2 + 110
svg = ['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">' % (W, H, W, H),
       '<rect width="100%" height="100%" fill="#ffffff"/>']
svg += p1
svg += p2

# legend
ly = H - 78
svg.append('<text x="20" y="%d" font-family="sans-serif" font-size="13" fill="#111">图例:</text>' % ly)
lx = 76
for unit, desc in [('CPU', 'CPU (RISC-V 核执行)'), ('总线', '总线 (AXI-Lite 事务)'), ('NPU', 'NPU 运算 (MAC 阵列)')]:
    svg.append('<rect x="%d" y="%d" width="14" height="14" rx="2" fill="%s"/>' % (lx, ly - 11, unit_color[unit]))
    svg.append('<text x="%d" y="%d" font-family="sans-serif" font-size="12" fill="#333">%s</text>' % (lx + 20, ly, desc))
    lx += 270
svg.append('<text x="20" y="%d" font-family="sans-serif" font-size="12" fill="#444">'
           '每个方括号 = [执行单元·阶段]；预处理 = 搬数/打包（GEMM 之前），后处理 = 读回/非线性/归一化/量化（GEMM 之后）。</text>' % (ly + 22))
svg.append('<text x="20" y="%d" font-family="sans-serif" font-size="12" fill="#444">'
           'TILES=%s   HW npurun=%s cycles   HW starts=%s   HW axi_w=%s   HW axi_r=%s</text>'
           % (ly + 42, info.get('TILES', '?'), info.get('HW npurun', '?'),
              info.get('HW starts', '?'), info.get('HW axi_w', '?'), info.get('HW axi_r', '?')))
svg.append('</svg>')
open(out_path, 'w', encoding='utf-8').write('\n'.join(svg))
print('wrote', out_path)
for label, val, unit, phase in cat_items:
    print('[%s·%s] %-28s %7d  %5.1f%%' % (unit, phase, label, val, 100.0 * val / max(total, 1)))
print('--- stages ---')
for name, val in stage_items:
    tag = stage_tag.get(name, ('?', ''))[0]
    print('[%s] %-12s %7d  %5.1f%%' % (tag, name, val, 100.0 * val / max(total, 1)))
