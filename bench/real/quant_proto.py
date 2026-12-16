import os, math, json
import torch
from transformers import AutoTokenizer, AutoModelForSequenceClassification

MODEL_DIR = r'G:/project_NPU/Tools/models/cross-encoder__ms-marco-TinyBERT-L-2-v2'
torch.set_grad_enabled(False)

def load_pair(tok, q, d, S=12):
    enc = tok(q, d, padding='max_length', truncation=True, max_length=S, return_tensors='pt')
    return enc

def fp32_forward(model, enc):
    bert = model.bert
    ids = enc['input_ids']; tt = enc.get('token_type_ids')
    if tt is None: tt = torch.zeros_like(ids)
    E = bert.embeddings(input_ids=ids, token_type_ids=tt)[0]
    acts = {'emb': E}
    h = E
    for li, layer in enumerate(bert.encoder.layer):
        sa = layer.attention.self
        q = sa.query(h); k = sa.key(h); v = sa.value(h)
        # split heads
        S, D = h.shape[0], h.shape[1]
        H = sa.num_attention_heads; dk = D // H
        qh = q.view(S, H, dk).transpose(0,1)  # H,S,dk
        kh = k.view(S, H, dk).transpose(0,1)
        vh = v.view(S, H, dk).transpose(0,1)
        scores = torch.matmul(qh, kh.transpose(-1,-2)) / math.sqrt(dk)
        probs = torch.softmax(scores, dim=-1)
        ctx = torch.matmul(probs, vh).transpose(0,1).reshape(S, D)
        ao = layer.attention.output.dense(ctx)
        h_att = layer.attention.output.LayerNorm(ao + h)
        i1 = layer.intermediate.dense(h_att)
        g = torch.nn.functional.gelu(i1)
        f2 = layer.output.dense(g)
        h_out = layer.output.LayerNorm(f2 + h_att)
        acts.update({f'L{li}_q':q, f'L{li}_k':k, f'L{li}_v':v,
                     f'L{li}_probs':probs, f'L{li}_ctx':ctx, f'L{li}_ao':ao,
                     f'L{li}_attn_ln':h_att, f'L{li}_f1':i1, f'L{li}_gelu':g,
                     f'L{li}_f2':f2, f'L{li}_out':h_out})
        h = h_out
    pooled = torch.tanh(bert.pooler.dense(h[0:1]))[0]
    logit = model.classifier(pooled)
    return logit.item(), acts, h

def pot_scale(maxabs, maxq=127.0):
    if maxabs <= 0: return 2.0**-7
    e = math.ceil(math.log2(maxabs / maxq))
    return 2.0**e, e

if __name__ == '__main__':
    tok = AutoTokenizer.from_pretrained(MODEL_DIR)
    model = AutoModelForSequenceClassification.from_pretrained(MODEL_DIR).eval()
    pairs = [("capital of france", "paris is the capital of france"),
             ("capital of france", "berlin is the capital of germany")]
    for q,d in pairs:
        enc = load_pair(tok,q,d)
        logit, acts, h = fp32_forward(model, enc)
        print('pair:',q,'|',d,'logit=',logit)
        print(' emb max', acts['emb'].abs().max().item(), 'hout max', h.abs().max().item())
        for li in range(2):
            for nm in ['q','k','v','probs','ctx','ao','attn_ln','f1','gelu','f2','out']:
                a = acts[f'L{li}_{nm}']
                mx = a.abs().max().item()
                sc,e = pot_scale(mx)
                print(f' L{li} {nm:8s} max={mx:.4f} e={e} scale={sc:.2e}')
