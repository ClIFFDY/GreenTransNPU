import os, math, json, sys
import numpy as np, torch
from transformers import AutoTokenizer, AutoModelForSequenceClassification
sys.path.insert(0, os.path.dirname(__file__))
from quant_sim import MODEL_DIR, pot_exp, e2s, fp32_layer_ranges

OUT_DIR = os.path.join(os.path.dirname(__file__), 'generated')
os.makedirs(OUT_DIR, exist_ok=True)
S_TOK = 12; HIDDEN=128; FFN=512; HEADS=2; HEAD_DIM=64

torch.set_grad_enabled(False)
tok = AutoTokenizer.from_pretrained(MODEL_DIR)
model = AutoModelForSequenceClassification.from_pretrained(MODEL_DIR).eval()

pairs = [("capital of france","paris is the capital of france"),
         ("capital of france","berlin is the capital of germany")]
calib_encs = [tok(q,d,padding='max_length',truncation=True,max_length=S_TOK,return_tensors='pt') for q,d in pairs]
act_max = {}
for enc in calib_encs:
    mx = fp32_layer_ranges(model, enc)
    for k,v in mx.items(): act_max[k] = max(act_max.get(k,0.0), v)

e = {}
e['emb'] = pot_exp(act_max['emb'])
for li in range(2):
    for nm in ['q','k','v','dot','probs','ctx','ao','attn_ln','f1','gelu','f2','out']:
        e[f'L{li}_{nm}'] = pot_exp(act_max[f'L{li}_{nm}'])
e['p'] = -7

def quant_w(W, ew):
    return torch.clamp(torch.round(W / e2s(ew)), -127, 127).to(torch.int8).numpy()

wq = {}; ew = {}; bq = {}; shifts = {}
def prep_linear(name, W, bias, e_in):
    mx = float(W.abs().max()); we = pot_exp(mx)
    e_w = e_in
    ew[name] = we
    wq[name] = quant_w(W, we)
    bq[name] = torch.round(bias / (e2s(we) * e2s(e_in))).to(torch.int32).numpy()
    return we

for li in range(2):
    layer = model.bert.encoder.layer[li]; att = layer.attention.self
    ein = e['emb'] if li==0 else e[f'L{li-1}_out']
    for nm, mod in [('q',att.query),('k',att.key),('v',att.value)]:
        we = prep_linear(f'L{li}_{nm}', mod.weight, mod.bias, ein)
        shifts[f'L{li}_{nm}'] = e[f'L{li}_{nm}'] - we - ein
    we = prep_linear(f'L{li}_wo', layer.attention.output.dense.weight, layer.attention.output.dense.bias, e[f'L{li}_ctx'])
    shifts[f'L{li}_wo'] = e[f'L{li}_ao'] - we - e[f'L{li}_ctx']
    we = prep_linear(f'L{li}_w1', layer.intermediate.dense.weight, layer.intermediate.dense.bias, e[f'L{li}_attn_ln'])
    shifts[f'L{li}_w1'] = e[f'L{li}_f1'] - we - e[f'L{li}_attn_ln']
    we = prep_linear(f'L{li}_w2', layer.output.dense.weight, layer.output.dense.bias, e[f'L{li}_gelu'])
    shifts[f'L{li}_w2'] = e[f'L{li}_f2'] - we - e[f'L{li}_gelu']
    shifts[f'L{li}_dot'] = e[f'L{li}_dot'] - e[f'L{li}_q'] - e[f'L{li}_k']
    shifts[f'L{li}_pv'] = e[f'L{li}_ctx'] - e['p'] - e[f'L{li}_v']

print('scales:', json.dumps({k:int(v) for k,v in e.items()}, indent=1))
print('weight exps:', {k:int(v) for k,v in ew.items()})
print('shifts:', shifts)
for k,v in shifts.items():
    assert 0 <= v <= 31, f'shift out of range {k}={v}'
    if k.endswith('_dot') or k.endswith('_pv'):
        assert 0 <= v <= 31, f'shift out of range {k}={v}'
# Also verify each K-block? K block accumulation internally int32; shift applied once final -> same total.
# 33-bit bias and accumulator check max not relevant.

# pack weights
def pack_linear(name, W, K_in, N_out):
    q = wq[name]
    kb_n = K_in // 64
    nt_n = N_out // 16
    words = np.zeros(nt_n * kb_n * 4 * 64, dtype=np.uint32)
    for nt in range(nt_n):
        for kb in range(kb_n):
            for g in range(4):
                for kk in range(64):
                    k = kb*64 + kk
                    w = 0
                    for j in range(4):
                        col = nt*16 + g*4 + j
                        v = int(q[col, k]) & 0xFF
                        w |= v << (8*j)
                    words[(((nt*kb_n + kb)*4 + g)*64) + kk] = w
    return words

packed = {}
for li in range(2):
    layer = model.bert.encoder.layer[li]; att = layer.attention.self
    for nm, W, Kin, Nout in [
        ('q', att.query.weight, HIDDEN, HIDDEN),
        ('k', att.key.weight, HIDDEN, HIDDEN),
        ('v', att.value.weight, HIDDEN, HIDDEN),
        ('wo', layer.attention.output.dense.weight, HIDDEN, HIDDEN),
        ('w1', layer.intermediate.dense.weight, HIDDEN, FFN),
        ('w2', layer.output.dense.weight, FFN, HIDDEN)]:
        packed[f'L{li}_{nm}'] = pack_linear(f'L{li}_{nm}', W, Kin, Nout)

# input pair 0
enc = calib_encs[0]
bert = model.bert
ids = enc['input_ids']; tt = enc['token_type_ids']
E = bert.embeddings(input_ids=ids, token_type_ids=tt)[0]
qE = torch.clamp(torch.round(E / e2s(e['emb'])), -127, 127).to(torch.int8).numpy()
print('qE shape', qE.shape, 'range', qE.min(), qE.max())

# reference quant sim using quant_sim functions
from quant_sim import ModelQ, quant_forward
class Holder: pass
mq = ModelQ(model, act_max)
# fix scales/weights consistent with above (ModelQ recomputes ew; should match)
for li in range(2):
    layer = model.bert.encoder.layer[li]; att = layer.attention.self
    ein = e['emb'] if li==0 else e[f'L{li-1}_out']
    mq.register_weight(f'L{li}_q', att.query.weight, att.query.bias, ein)
    mq.register_weight(f'L{li}_k', att.key.weight, att.key.bias, ein)
    mq.register_weight(f'L{li}_v', att.value.weight, att.value.bias, ein)
    mq.register_weight(f'L{li}_wo', layer.attention.output.dense.weight, layer.attention.output.dense.bias, e[f'L{li}_ctx'])
    mq.register_weight(f'L{li}_w1', layer.intermediate.dense.weight, layer.intermediate.dense.bias, e[f'L{li}_attn_ln'])
    mq.register_weight(f'L{li}_w2', layer.output.dense.weight, layer.output.dense.bias, e[f'L{li}_gelu'])
logit_q, loginfo = quant_forward(mq, enc)
logit_fp32 = model(**enc).logits.item()
print('FP32 logit:', logit_fp32, 'Quant sim logit:', logit_q)

# build GELU activation LUTs (256x8 -> 64 words each) matching quant_sim
def build_gelu_lut(e_in, e_out):
    qs = torch.arange(-128, 128, dtype=torch.int32)
    xs = qs.to(torch.float32) * float(e2s(e_in))
    g = torch.nn.functional.gelu(xs)
    qg = torch.clamp(torch.round(g / float(e2s(e_out))), -127, 127).to(torch.int32).numpy()
    arr = np.zeros(256, dtype=np.uint8)
    for raw in range(256):
        sv = raw if raw < 128 else raw - 256
        arr[raw] = int(qg[sv + 128]) & 0xFF
    words = []
    for w in range(64):
        words.append(int(arr[w*4]) | (int(arr[w*4+1]) << 8) | (int(arr[w*4+2]) << 16) | (int(arr[w*4+3]) << 24))
    return words

gelu_luts = {}
for li in range(2):
    gelu_luts[f'L{li}'] = build_gelu_lut(e[f'L{li}_f1'], e[f'L{li}_gelu'])

# ---------------- quantized classifier head (MAC GEMV + postproc tanh LUT) ----------------
HEAD_E_H = -4       # hCls int8 scale exponent
HEAD_E_LIN = -5     # pooler pre-tanh Q8 scale exponent
HEAD_E_POOL = -7    # pooled tanh Q8 scale exponent

pooler_w = model.bert.pooler.dense.weight.detach().cpu().numpy().astype(np.float32)
pooler_b = model.bert.pooler.dense.bias.detach().cpu().numpy().astype(np.float32)
cls_w = model.classifier.weight.detach().cpu().numpy().reshape(-1).astype(np.float32)
cls_b = float(model.classifier.bias.detach().cpu().numpy().reshape(-1)[0])

e_wp = pot_exp(float(np.abs(pooler_w).max()))
ew['head_pool'] = e_wp
wq['head_pool'] = quant_w(torch.tensor(pooler_w), e_wp)
bq['head_pool'] = torch.round(torch.tensor(pooler_b) / (e2s(e_wp) * e2s(HEAD_E_H))).to(torch.int32).numpy()
sh_head_pool = HEAD_E_LIN - e_wp - HEAD_E_H
assert 0 <= sh_head_pool <= 31, f'head pooler shift {sh_head_pool}'
packed['head_pool'] = pack_linear('head_pool', torch.tensor(pooler_w), HIDDEN, HIDDEN)

e_wc = pot_exp(float(np.abs(cls_w).max()))
cls_w_q = np.clip(np.round(cls_w / e2s(e_wc)), -127, 127).astype(np.int8)
cls_b_q = int(round(cls_b / (e2s(HEAD_E_POOL) * e2s(e_wc))))
tanh_qs = np.arange(-128, 128, dtype=np.int32)
tanh_z = tanh_qs.astype(np.float32) * float(e2s(HEAD_E_LIN))
tanh_y = np.tanh(tanh_z)
tanh_q = np.clip(np.round(tanh_y / float(e2s(HEAD_E_POOL))), -127, 127).astype(np.int32)
tanh_arr = np.zeros(256, dtype=np.uint8)
for raw in range(256):
    sv = raw if raw < 128 else raw - 256
    tanh_arr[raw] = int(tanh_q[sv + 128]) & 0xFF
tanh_lut = []
for w in range(64):
    tanh_lut.append(int(tanh_arr[w*4]) | (int(tanh_arr[w*4+1]) << 8) |
                     (int(tanh_arr[w*4+2]) << 16) | (int(tanh_arr[w*4+3]) << 24))
print('head params: e_h=%d e_lin=%d e_pool=%d e_wp=%d sh=%d e_wc=%d' %
      (HEAD_E_H, HEAD_E_LIN, HEAD_E_POOL, e_wp, sh_head_pool, e_wc))

# write generated C header/data
def fmt_int_array(name, arr, ctype='int'):
    vals = [str(int(x)) for x in np.asarray(arr).reshape(-1)]
    lines = []; 
    for i in range(0, len(vals), 16):
        lines.append('  ' + ', '.join(vals[i:i+16]) + ',')
    return f'const {ctype} {name}[{len(vals)}] __attribute__((aligned(16))) = {{\n' + '\n'.join(lines) + '\n};\n\n'

hdr = []
hdr.append('#ifndef MODEL_DATA_H\n#define MODEL_DATA_H\n')
hdr.append(f'#define S_TOK {S_TOK}\n#define HIDDEN {HIDDEN}\n#define FFN {FFN}\n#define HEADS {HEADS}\n#define HEAD_DIM {HEAD_DIM}\n')
for k,v in e.items(): hdr.append(f'#define E_{k.upper()} ({int(v)})\n')
for k,v in shifts.items(): hdr.append(f'#define SH_{k.upper()} ({int(v)})\n')
for li in range(2):
    layer = model.bert.encoder.layer[li]
    for nm, mod in [('LN1', layer.attention.output.LayerNorm), ('LN2', layer.output.LayerNorm)]:
        hdr.append(f'extern const float L{li}_{nm}_W[HIDDEN];\n')
        hdr.append(f'extern const float L{li}_{nm}_B[HIDDEN];\n')
hdr.append('extern const float POOLER_W[HIDDEN*HIDDEN];\nextern const float POOLER_B[HIDDEN];\n')
hdr.append('extern const float CLS_W[HIDDEN];\nextern const float CLS_B[1];\n')
hdr.append('extern const signed char EMB_Q[S_TOK*HIDDEN];\n')
for k in gelu_luts: hdr.append(f'extern const unsigned int GELU_LUT_{k}[64];\n')
for k in packed: hdr.append(f'extern const unsigned int W_{k.upper()}[];\n')
for k in packed: hdr.append(f'extern const int B_{k.upper()}[];\n')
hdr.append(f'#define E_HEAD_H ({HEAD_E_H})\n#define E_HEAD_LIN ({HEAD_E_LIN})\n#define E_HEAD_POOL ({HEAD_E_POOL})\n')
hdr.append(f'#define E_HEAD_CLS_W ({int(e_wc)})\n#define SH_HEAD_POOLER ({int(sh_head_pool)})\n')
hdr.append('extern const signed char W_HEAD_CLS[HIDDEN];\nextern const int B_HEAD_CLS[1];\n')
hdr.append('extern const unsigned int TANH_LUT[64];\n')
hdr.append('#endif\n')
open(os.path.join(OUT_DIR,'model_data.h'),'w').write(''.join(hdr))

parts = ['#include "model_data.h"\n\n']
for k in sorted(packed):
    for li in range(2):
        pass
for li in range(2):
    layer = model.bert.encoder.layer[li]
    for nm, mod in [('q',layer.attention.self.query),('k',layer.attention.self.key),('v',layer.attention.self.value),
                    ('wo',layer.attention.output.dense),('w1',layer.intermediate.dense),('w2',layer.output.dense)]:
        key = f'L{li}_{nm}'
        parts.append(fmt_int_array(f'W_{key.upper()}', packed[key], 'unsigned int'))
        parts.append(fmt_int_array(f'B_{key.upper()}', bq[key], 'int'))
for li in range(2):
    layer = model.bert.encoder.layer[li]
    for nm, ln in [('LN1', layer.attention.output.LayerNorm), ('LN2', layer.output.LayerNorm)]:
        for suf, arr in [('W', ln.weight), ('B', ln.bias)]:
            vals = ', '.join('%.8ef' % float(x) for x in arr.numpy().reshape(-1))
            parts.append(f'const float L{li}_{nm}_{suf}[{HIDDEN}] = {{{vals}}};\n\n')
vals = ', '.join('%.8ef' % float(x) for x in model.bert.pooler.dense.weight.numpy().reshape(-1))
parts.append(f'const float POOLER_W[{HIDDEN*HIDDEN}] = {{{vals}}};\n\n')
vals = ', '.join('%.8ef' % float(x) for x in model.bert.pooler.dense.bias.numpy().reshape(-1))
parts.append(f'const float POOLER_B[{HIDDEN}] = {{{vals}}};\n\n')
vals = ', '.join('%.8ef' % float(x) for x in model.classifier.weight.numpy().reshape(-1))
parts.append(f'const float CLS_W[{HIDDEN}] = {{{vals}}};\n\n')
parts.append(f'const float CLS_B[1] = {{%.8ef}};\n\n' % float(model.classifier.bias.numpy().reshape(-1)[0]))
parts.append(fmt_int_array('EMB_Q', qE, 'signed char'))
for k in sorted(gelu_luts):
    parts.append(fmt_int_array(f'GELU_LUT_{k}', np.array(gelu_luts[k], dtype=np.uint32), 'unsigned int'))
parts.append(fmt_int_array('W_HEAD_POOL', packed['head_pool'], 'unsigned int'))
parts.append(fmt_int_array('B_HEAD_POOL', bq['head_pool'], 'int'))
parts.append(fmt_int_array('W_HEAD_CLS', cls_w_q, 'signed char'))
parts.append(fmt_int_array('B_HEAD_CLS', np.array([cls_b_q], dtype=np.int32), 'int'))
parts.append(fmt_int_array('TANH_LUT', np.array(tanh_lut, dtype=np.uint32), 'unsigned int'))
open(os.path.join(OUT_DIR,'model_data.c'),'w').write(''.join(parts))

meta = {'pair': pairs[0], 'fp32_logit': float(logit_fp32), 'quant_logit': float(logit_q),
        'scales': {k:int(v) for k,v in e.items()}, 'shifts': {k:int(v) for k,v in shifts.items()},
        'bias_max_abs': int(max(np.abs(v).max() for v in bq.values()))}
open(os.path.join(OUT_DIR,'meta.json'),'w').write(json.dumps(meta, indent=1))
print('wrote generated/model_data.c/h, meta')
print('bias_max_abs:', meta['bias_max_abs'])
