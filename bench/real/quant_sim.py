import math, numpy as np, torch
from transformers import AutoTokenizer, AutoModelForSequenceClassification

MODEL_DIR = r'G:/project_NPU/Tools/models/cross-encoder__ms-marco-TinyBERT-L-2-v2'

def pot_exp(maxabs, maxq=127.0):
    if maxabs <= 1e-12: return -7
    return math.ceil(math.log2(maxabs / maxq))

def e2s(e): return 2.0 ** e

class ModelQ:
    def __init__(self, model, act_max):
        self.model = model
        self.act_max = act_max
        self.ew = {}
        self.qW = {}
        self.bq_scales = {}
        self.bias = {}
        self.ln_params = {}
        self.pooler = {}
        self.cls = {}

    def register_weight(self, name, W, bias, e_in):
        maxw = float(W.abs().max())
        ew = pot_exp(maxw)
        sw = e2s(ew)
        qW = torch.clamp(torch.round(W / sw), -127, 127).to(torch.int8)
        bq = torch.round(bias / (sw * e2s(e_in))).to(torch.int32)
        self.ew[name] = ew
        self.qW[name] = qW.numpy()
        self.bias[name] = bq.numpy()

    def hw_gemm(self, qA, qB, bias_q, shift):
        # qA int32 [M,K], qB int32 [K,N], bias_q int32[N]
        acc = qA.astype(np.int32) @ qB.astype(np.int32) + bias_q.astype(np.int32)
        if shift > 0:
            acc = (acc + np.int32(1 << (shift - 1))) >> shift
        elif shift < 0:
            acc = acc << (-shift)
        return np.clip(acc, -128, 127).astype(np.int8)

    def linear(self, name, qX, e_in, e_out_max, bias_add=True):
        W = self.qW[name]  # [N,K]
        bias = self.bias[name] if bias_add else np.zeros(W.shape[0], dtype=np.int32)
        e_out = pot_exp(e_out_max)
        ew = self.ew[name]
        shift = e_out - ew - e_in
        if shift < 0:
            e_out += -shift
            shift = e_out - ew - e_in
        # bias was computed using e_in; ok
        qOut = self.hw_gemm(qX.astype(np.int32), W.T.astype(np.int32), bias, shift)
        return qOut, e_out

def fp32_layer_ranges(model, enc):
    # returns maxabs per activation name from FP32 forward (using earlier manual forward)
    bert = model.bert
    ids = enc['input_ids']; tt = enc.get('token_type_ids')
    if tt is None: tt = torch.zeros_like(ids)
    E = bert.embeddings(input_ids=ids, token_type_ids=tt)[0]
    mx = {'emb': E.abs().max().item()}
    h = E
    for li, layer in enumerate(bert.encoder.layer):
        sa = layer.attention.self
        q = sa.query(h); k = sa.key(h); v = sa.value(h)
        S, D = h.shape; H = sa.num_attention_heads; dk = D // H
        qh = q.view(S,H,dk).transpose(0,1); kh = k.view(S,H,dk).transpose(0,1); vh = v.view(S,H,dk).transpose(0,1)
        dot = torch.matmul(qh, kh.transpose(-1,-2))
        scores = dot / math.sqrt(dk)
        probs = torch.softmax(scores, dim=-1)
        ctx = torch.matmul(probs, vh).transpose(0,1).reshape(S,D)
        ao = layer.attention.output.dense(ctx)
        h_att = layer.attention.output.LayerNorm(ao + h)
        f1 = layer.intermediate.dense(h_att)
        g = torch.nn.functional.gelu(f1)
        f2 = layer.output.dense(g)
        h_out = layer.output.LayerNorm(f2 + h_att)
        for nm, val in [('q',q),('k',k),('v',v),('dot',dot),('probs',probs),('ctx',ctx),('ao',ao),
                        ('attn_ln',h_att),('f1',f1),('gelu',g),('f2',f2),('out',h_out)]:
            mx[f'L{li}_{nm}'] = max(mx.get(f'L{li}_{nm}',0), val.abs().max().item())
        h = h_out
    return mx

def quant_forward(modelQ, enc, S=12):
    model = modelQ.model
    bert = model.bert
    ids = enc['input_ids']; tt = enc.get('token_type_ids')
    if tt is None: tt = torch.zeros_like(ids)
    E = bert.embeddings(input_ids=ids, token_type_ids=tt)[0]
    e_emb = pot_exp(float(E.abs().max()))
    qE = torch.clamp(torch.round(E / e2s(e_emb)), -127, 127).to(torch.int8).numpy()
    hidden_float = torch.from_numpy(qE.astype(np.float32) * e2s(e_emb))  # host only knows quantized embedding
    e_hidden = e_emb
    log = {'e_emb': e_emb}

    # register linear weights if not already? done outside
    for li in range(2):
        layer = bert.encoder.layer[li]
        # Q/K/V linear
        qQ, e_q = modelQ.linear(f'L{li}_q', qE, e_hidden, modelQ.act_max[f'L{li}_q'])
        qK, e_k = modelQ.linear(f'L{li}_k', qE, e_hidden, modelQ.act_max[f'L{li}_k'])
        qV, e_v = modelQ.linear(f'L{li}_v', qE, e_hidden, modelQ.act_max[f'L{li}_v'])
        qQ_t = torch.from_numpy(qQ.astype(np.float32)); qK_t = torch.from_numpy(qK.astype(np.float32)); qV_t = torch.from_numpy(qV.astype(np.float32))
        H = 2; dk = 64
        ctx_q = np.zeros((S,128), dtype=np.int8)
        e_ctx = pot_exp(modelQ.act_max[f'L{li}_ctx'])
        for h in range(H):
            Qh = qQ[:, h*dk:(h+1)*dk].astype(np.int32)
            Kh = qK[:, h*dk:(h+1)*dk].astype(np.int32)
            # scores = Q_h K_h^T
            e_dot_raw = pot_exp(modelQ.act_max[f'L{li}_dot'])
            shift_s = e_dot_raw - e_q - e_k
            if shift_s < 0:
                e_dot_raw += -shift_s; shift_s = 0
            qS = modelQ.hw_gemm(Qh, Kh.T, np.zeros(S,dtype=np.int32), shift_s)
            score_real = qS.astype(np.float32) * e2s(e_dot_raw) / math.sqrt(dk)
            sm = np.exp(score_real - score_real.max(axis=1, keepdims=True))
            sm = sm / sm.sum(axis=1, keepdims=True)
            e_p = -7
            qP = np.clip(np.round(sm / e2s(e_p)), 0, 127).astype(np.int32)
            # PV
            shift_pv = e_ctx - e_p - e_v
            if shift_pv < 0:
                e_ctx_use = e_ctx - shift_pv; shift_pv = 0
            else:
                e_ctx_use = e_ctx
            qO = modelQ.hw_gemm(qP, qV[:, h*dk:(h+1)*dk].astype(np.int32), np.zeros(dk,dtype=np.int32), shift_pv)
            ctx_q[:, h*dk:(h+1)*dk] = qO
        # Wo linear on context
        qAo, e_ao = modelQ.linear(f'L{li}_wo', ctx_q, e_ctx, modelQ.act_max[f'L{li}_ao'])
        # host: residual + LN1
        h_att = torch.from_numpy(qAo.astype(np.float32) * e2s(e_ao)) + hidden_float.clone()
        attn_out_lin = layer.attention.output.LayerNorm(h_att)
        e_attnln = pot_exp(modelQ.act_max[f'L{li}_attn_ln'])
        qLN1 = torch.clamp(torch.round(attn_out_lin / e2s(e_attnln)), -127, 127).to(torch.int8).numpy()
        # FFN W1
        qF1, e_f1 = modelQ.linear(f'L{li}_w1', qLN1, e_attnln, modelQ.act_max[f'L{li}_f1'])
        # GELU host
        f1_float = torch.from_numpy(qF1.astype(np.float32)) * e2s(e_f1)
        g = torch.nn.functional.gelu(f1_float)
        e_g = pot_exp(modelQ.act_max[f'L{li}_gelu'])
        qG = torch.clamp(torch.round(g / e2s(e_g)), -127, 127).to(torch.int8).numpy()
        # FFN W2
        qF2, e_f2 = modelQ.linear(f'L{li}_w2', qG, e_g, modelQ.act_max[f'L{li}_f2'])
        # residual + LN2
        h2 = torch.from_numpy(qF2.astype(np.float32) * e2s(e_f2)) + attn_out_lin.clone()
        h_out = layer.output.LayerNorm(h2)
        e_out = pot_exp(modelQ.act_max[f'L{li}_out'])
        qE = torch.clamp(torch.round(h_out / e2s(e_out)), -127, 127).to(torch.int8).numpy()
        hidden_float = torch.from_numpy(qE.astype(np.float32) * e2s(e_out))  # host only quantized for residual? keep quantized like firmware
        # Actually firmware keeps float hidden; but for sim use float h_out for residual next layer?
        hidden_float = h_out.float()  # keep float hidden for next layer residual; qE for matmul input
        e_hidden = e_out
        log.update({f'L{li}_eout': e_out, f'L{li}_attnln':e_attnln, f'L{li}_eg':e_g, f'L{li}_ef1':e_f1, f'L{li}_ef2':e_f2, f'L{li}_eao':e_ao})
    # pooler float using original weights
    cls_h = hidden_float[0]
    pooler = bert.pooler.dense
    p = torch.tanh(torch.nn.functional.linear(cls_h.unsqueeze(0), pooler.weight.cpu(), pooler.bias.cpu()))[0]
    clf = model.classifier
    logit = (torch.nn.functional.linear(p.unsqueeze(0), clf.weight.cpu(), clf.bias.cpu())).item()
    return logit, log

if __name__ == '__main__':
    torch.set_grad_enabled(False)
    tok = AutoTokenizer.from_pretrained(MODEL_DIR)
    model = AutoModelForSequenceClassification.from_pretrained(MODEL_DIR).eval()
    calib_pairs = [("capital of france","paris is the capital of france"),
                   ("capital of france","berlin is the capital of germany")]
    act_max = {}
    for q,d in calib_pairs:
        enc = tok(q,d,padding='max_length',truncation=True,max_length=12,return_tensors='pt')
        mx = fp32_layer_ranges(model, enc)
        for k,v in mx.items(): act_max[k] = max(act_max.get(k,0), v)
    # build model quant weights
    mq = ModelQ(model, act_max)
    # embedding scale in for weights/bias: use e from act_max emb
    e_emb = pot_exp(act_max['emb'])
    for li in range(2):
        layer = model.bert.encoder.layer[li]
        att = layer.attention.self
        mq.register_weight(f'L{li}_q', att.query.weight, att.query.bias, e_emb if li==0 else pot_exp(act_max[f'L{li-1}_out']))
        mq.register_weight(f'L{li}_k', att.key.weight, att.key.bias, e_emb if li==0 else pot_exp(act_max[f'L{li-1}_out']))
        mq.register_weight(f'L{li}_v', att.value.weight, att.value.bias, e_emb if li==0 else pot_exp(act_max[f'L{li-1}_out']))
        mq.register_weight(f'L{li}_wo', layer.attention.output.dense.weight, layer.attention.output.dense.bias, pot_exp(act_max[f'L{li}_ctx']))
        mq.register_weight(f'L{li}_w1', layer.intermediate.dense.weight, layer.intermediate.dense.bias, pot_exp(act_max[f'L{li}_attn_ln']))
        mq.register_weight(f'L{li}_w2', layer.output.dense.weight, layer.output.dense.bias, pot_exp(act_max[f'L{li}_gelu']))
    for q,d in calib_pairs:
        enc = tok(q,d,padding='max_length',truncation=True,max_length=12,return_tensors='pt')
        logit32 = model(**enc).logits.item()
        logitq, log = quant_forward(mq, enc)
        print(f'{q} | {d}: fp32={logit32:.4f} quant={logitq:.4f} diff={logitq-logit32:.4f}')
        print('   weights scale exponents:', mq.ew)
