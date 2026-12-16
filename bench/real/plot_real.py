#!/usr/bin/env python3
import sys, re
log_path = sys.argv[1] if len(sys.argv)>1 else 'run.log'
out_path = sys.argv[2] if len(sys.argv)>2 else 'build/real_bars.svg'
base_path = sys.argv[3] if len(sys.argv)>3 else None

def parse(path):
    stage={}; cats={}; hw={}; logit=None
    for line in open(path,encoding='utf-8',errors='ignore'):
        m=re.match(r'STAGE\s+(\S+)\s+(-?\d+)',line)
        if m: stage[m.group(1)]=int(m.group(2)); continue
        m=re.match(r'CAT\s+(\S+)\s+(-?\d+)',line)
        if m: cats[m.group(1)]=int(m.group(2)); continue
        m=re.match(r'HW\s+(\w+)\s+(-?\d+)',line)
        if m: hw[m.group(1)]=int(m.group(2)); continue
        m=re.match(r'LOGIT_M\s+(-?\d+)',line)
        if m: logit=int(m.group(1))
    return stage,cats,hw,logit

stage,cats,hw,logit = parse(log_path)
b_stage,b_cats,b_hw,b_logit = parse(base_path) if base_path else ({},{},{},None)
total=cats.get('total',1); btotal=b_cats.get('total',total)

cat_defs=[
 ('pack',  '激活打包 (int8->32位字)', 'CPU', '预处理'),
 ('busw',  'AXI 写 A/B + 配置/LUT',  '总线', '预处理'),
 ('poll',  'GEMM start + poll',      'NPU', '运算'),
 ('busr',  'AXI 读 C',               '总线', '后处理'),
 ('softmax','Softmax (vector HW)',  'CPU', '后处理'),
 ('ln',    'LayerNorm x4 (vector HW)','CPU', '后处理'),
 ('gelu',  'GELU x2 layers (CPU -> NPU LUT)','CPU', '后处理'),
 ('quant', '量化/解包/残差',         'CPU', '后处理'),
 ('head',  'Pooler + Classifier head (MAC HW)','CPU', '后处理'),
]
cur_items=[]
for key,label,unit,phase in cat_defs:
    v=cats.get(key,0); cur_items.append((key,label,unit,phase,v,b_cats.get(key,0)))
used=sum(x[4] for x in cur_items)
if total-used>0:
    cur_items.append(('other','循环/控制开销','CPU','预处理',total-used,b_cats.get('other',max(0,btotal-sum(v for k,v in b_cats.items() if k in [d[0] for d in cat_defs] and k!='total')))))
cur_items.sort(key=lambda x:-max(x[4],x[5] if base_path else 0))
unit_color={'CPU':'#3b82f6','总线':'#f59e0b','NPU':'#10b981'}

W=1040; H=1120; left=390; right=240; plotw=W-left-right
out=['<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">'%(W,H,W,H),
     '<rect width="100%" height="100%" fill="#ffffff"/>',
     '<text x="20" y="28" font-family="sans-serif" font-size="16" font-weight="bold" fill="#111">TinyBERT-L-2 reranker: current vs previous profiling (S=12, D=128, 2 layers, FFN=512)</text>']
if base_path:
    out.append('<text x="20" y="48" font-family="sans-serif" font-size="12" fill="#333">total: %d -> %d cycles, speedup %.3fx; LOGIT_M: %s -> %s (unchanged expected); HW npurun: %d -> %d</text>'
               % (btotal,total,btotal/total if total else 0, str(b_logit), str(logit), b_hw.get('npurun',0), hw.get('npurun',0)))
else:
    out.append('<text x="20" y="48" font-family="sans-serif" font-size="12" fill="#333">total=%d cycles; LOGIT_M=%s; HW npurun=%d, starts=%d, axi_w=%d, axi_r=%d</text>'
               % (total,str(logit),hw.get('npurun',0),hw.get('starts',0),hw.get('axi_w',0),hw.get('axi_r',0)))

bar_h=15; gap=10; y=72
maxv=max([x[4] for x in cur_items]+[x[5] for x in cur_items]+[1])
out.append('<text x="20" y="%d" font-family="sans-serif" font-size="14" font-weight="bold" fill="#111">按执行单元/阶段分类 (gray=previous, color=current; right = current (speedup))</text>'%(y+14)); y+=30
for key,label,unit,phase,cv,bv in cur_items:
    lbl='[%s·%s] %s'%(unit,phase,label)
    out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="11" text-anchor="end" fill="#222">%s</text>'%(left-8,y+13,lbl))
    if base_path:
        wb=max(2,int(plotw*bv/maxv)) if bv>0 else 0
        out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="2" fill="#9ca3af"/>'%(left,y,wb,bar_h))
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="10" fill="#555">prev %d</text>'%(left+wb+4,y+11,bv))
    wc=max(2,int(plotw*cv/maxv)) if cv>0 else 0
    if cv>0:
        out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="2" fill="%s"/>'%(left,y+bar_h+2,wc,bar_h,unit_color[unit]))
    if base_path and bv>0 and cv>0:
        ratio_txt='%.2fx'%(bv/cv)
    elif base_path and bv>0 and cv==0:
        ratio_txt='removed'
    else:
        ratio_txt='%.1f%%'%(100.0*cv/total)
    out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="10" fill="#111">%d (%s)</text>'%(left+wc+4,y+bar_h+12,cv,ratio_txt))
    y+=2*bar_h+gap+2

y+=14
stages=[k for k in stage if k.startswith('L')]
maxs=max([stage.get(k,0) for k in stages]+[b_stage.get(k,0) for k in stages]+[1])
out.append('<text x="20" y="%d" font-family="sans-serif" font-size="14" font-weight="bold" fill="#111">按层总耗时</text>'%(y+14)); y+=30
for k in sorted(stages):
    cv=stage.get(k,0); bv=b_stage.get(k,0)
    out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="11" text-anchor="end" fill="#222">%s</text>'%(left-8,y+13,k))
    if base_path:
        wb=max(2,int(plotw*bv/maxs)) if bv>0 else 0
        out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="2" fill="#9ca3af"/>'%(left,y,wb,bar_h))
        out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="10" fill="#555">prev %d</text>'%(left+wb+4,y+11,bv))
    wc=max(2,int(plotw*cv/maxs)) if cv>0 else 0
    out.append('<rect x="%d" y="%d" width="%d" height="%d" rx="2" fill="#8b5cf6"/>'%(left,y+bar_h+2,wc,bar_h))
    out.append('<text x="%d" y="%d" font-family="sans-serif" font-size="10" fill="#111">%d (%s)</text>'%(left+wc+4,y+bar_h+12,cv,('%.2fx'%(bv/cv)) if base_path and bv>0 and cv>0 else '%.1f%%'%(100.0*cv/total)))
    y+=2*bar_h+gap+2
ly=H-58
out.append('<text x="20" y="%d" font-family="sans-serif" font-size="12" fill="#111">图例: 灰条=previous, 彩条=current (蓝 CPU, 橙 总线, 绿 NPU); 括号为加速比 previous/current。</text>'%ly)
out.append('<text x="20" y="%d" font-family="sans-serif" font-size="11" fill="#555">注意: picorv32 的 float 由 libgcc 软件浮点 + newlib libm 执行，CPU 向量算子绝对 cycles 被放大; 该图用于同平台 A/B 加速比对比。</text>'%(ly+18))
out.append('</svg>')
open(out_path,'w',encoding='utf-8').write('\n'.join(out))
print('wrote',out_path)
if base_path:
    print('total %d -> %d speedup %.3fx'%(btotal,total,btotal/total))
    for key,label,unit,phase,cv,bv in cur_items:
        print('%-10s %12d -> %12d  %s'%(key,bv,cv,('%.2fx'%(bv/cv)) if cv else 'removed'))
