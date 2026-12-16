// Real-model runtime: TinyBERT-L-2 MS-MARCO reranker encoder layers on NPU
// S=12 tokens, hidden=128, heads=2, head_dim=64, FFN=512, 2 layers
#include "../generated/model_data.h"

extern float expf(float);
extern float sqrtf(float);
extern float tanhf(float);
extern float erff(float);
extern float roundf(float);

int *__errno(void) { static int e; return &e; }

static inline unsigned int rdcycle(void)
{
    unsigned int v;
    __asm__ volatile("rdcycle %0" : "=r"(v));
    return v;
}

static inline void npu_wr(unsigned int addr, unsigned int data)
{
    *(volatile unsigned int *)(0x40000000u + addr) = data;
}

static inline unsigned int npu_rd(unsigned int addr)
{
    return *(volatile unsigned int *)(0x40000000u + addr);
}

#define EXIT_REG  (*(volatile unsigned int *)0x50000000u)
#define PRINT_REG (*(volatile unsigned int *)0x50000004u)
#define PUTC_REG  (*(volatile unsigned int *)0x50000030u)
#define HW_CYCLES (*(volatile unsigned int *)0x50000008u)
#define HW_NPURUN (*(volatile unsigned int *)0x5000000Cu)
#define HW_STARTS (*(volatile unsigned int *)0x50000010u)
#define HW_AXIW   (*(volatile unsigned int *)0x50000014u)
#define HW_AXIR   (*(volatile unsigned int *)0x50000018u)
#define HW_DONE   (*(volatile unsigned int *)0x5000001Cu)

static void putc_(int c) { PUTC_REG = (unsigned int)c; }
static void puts_(const char *s) { while (*s) putc_(*s++); }
static void print_uint(unsigned int v)
{
    char b[12]; int i = 0;
    if (v == 0u) { putc_('0'); return; }
    while (v) { b[i++] = (char)('0' + v % 10u); v /= 10u; }
    while (i) putc_(b[--i]);
}
static void print_int(int v)
{
    if (v < 0) { putc_('-'); print_uint((unsigned int)(-v)); }
    else print_uint((unsigned int)v);
}
static void print_kv(const char *k, int v)
{
    puts_(k); putc_(' '); print_int(v); putc_('\n');
}

static unsigned int tc_pack, tc_busw, tc_poll, tc_busr;
static unsigned int tc_softmax, tc_ln, tc_gelu, tc_quant, tc_head;
static unsigned int pa[64], pb[64];

static float scale2f(int e)
{
    float s = 1.0f;
    int i;
    if (e >= 0) { for (i = 0; i < e; i++) s *= 2.0f; }
    else { for (i = 0; i < -e; i++) s *= 0.5f; }
    return s;
}

static signed char clamp127(int v)
{
    if (v > 127) return (signed char)127;
    if (v < -127) return (signed char)(-127);
    return (signed char)v;
}

static void load_lut(const unsigned int *lut)
{
    int i;
    for (i = 0; i < 64; i++)
        npu_wr(0x400u + (unsigned int)(i << 2), lut[i]);
}

// ---------------- generic linear GEMM ----------------
// qX: [S_TOK][kin] int8; W packed NPU words; bias int32 array [nout]
static void linear_gemm(const signed char *qX, int kin, int nout,
                        const unsigned int *wp, const int *bias,
                        int shift, int act, signed char *qY)
{
    int nt, mt, kb, kk, r, j;
    int kb_n = kin >> 6;
    int nt_n = nout >> 2;
    int mt_n = S_TOK >> 2;
    unsigned int c1, c2, cw[4];

    c1 = rdcycle();
    npu_wr(0x008u, ((unsigned int)shift) | (((unsigned int)act) << 6));
    c2 = rdcycle(); tc_busw += (c2 - c1);

    for (nt = 0; nt < nt_n; nt++) {
        c1 = rdcycle();
        npu_wr(12u, (unsigned int)bias[nt*4 + 0]);
        npu_wr(16u, (unsigned int)bias[nt*4 + 1]);
        npu_wr(20u, (unsigned int)bias[nt*4 + 2]);
        npu_wr(24u, (unsigned int)bias[nt*4 + 3]);
        c2 = rdcycle(); tc_busw += (c2 - c1);

        for (mt = 0; mt < mt_n; mt++) {
            for (kb = 0; kb < kb_n; kb++) {
                c1 = rdcycle();
                for (kk = 0; kk < 64; kk++) {
                    int k = (kb << 6) + kk;
                    pa[kk] = ((unsigned int)(unsigned char)qX[(mt*4+0)*kin + k])
                           | ((unsigned int)(unsigned char)qX[(mt*4+1)*kin + k] << 8)
                           | ((unsigned int)(unsigned char)qX[(mt*4+2)*kin + k] << 16)
                           | ((unsigned int)(unsigned char)qX[(mt*4+3)*kin + k] << 24);
                }
                c2 = rdcycle(); tc_pack += (c2 - c1);

                c1 = rdcycle();
                for (kk = 0; kk < 64; kk++)
                    npu_wr(0x100u + (unsigned int)(kk << 2), pa[kk]);
                for (kk = 0; kk < 64; kk++)
                    npu_wr(0x200u + (unsigned int)(kk << 2), wp[(nt*kb_n + kb)*64 + kk]);
                c2 = rdcycle(); tc_busw += (c2 - c1);

                c1 = rdcycle();
                npu_wr(0x000u, (8u << 1) | ((kb == kb_n - 1) ? 32u : 0u) | 1u);
                while ((npu_rd(0x004u) & 1u) == 0u) { }
                c2 = rdcycle(); tc_poll += (c2 - c1);
            }
            c1 = rdcycle();
            cw[0] = npu_rd(768u); cw[1] = npu_rd(772u);
            cw[2] = npu_rd(776u); cw[3] = npu_rd(780u);
            c2 = rdcycle(); tc_busr += (c2 - c1);

            c1 = rdcycle();
            for (r = 0; r < 4; r++)
                for (j = 0; j < 4; j++)
                    qY[(mt*4 + r)*nout + nt*4 + j] = (signed char)((cw[r] >> (8*j)) & 0xFFu);
            c2 = rdcycle(); tc_quant += (c2 - c1);
        }
    }
}

// ---------------- attention scores: Q_h * K_h^T ----------------
static void attn_scores_head(const signed char *qQ, const signed char *qK, int h,
                             int shift, signed char *qS)
{
    int nt, mt, kk, r, j;
    unsigned int c1, c2, cw[4];
    const int off = h * 64;

    c1 = rdcycle();
    npu_wr(0x008u, (unsigned int)shift);
    npu_wr(12u, 0u); npu_wr(16u, 0u); npu_wr(20u, 0u); npu_wr(24u, 0u);
    c2 = rdcycle(); tc_busw += (c2 - c1);

    for (nt = 0; nt < 3; nt++) {
        for (mt = 0; mt < 3; mt++) {
            c1 = rdcycle();
            for (kk = 0; kk < 64; kk++) {
                pa[kk] = ((unsigned int)(unsigned char)qQ[(mt*4+0)*HIDDEN + off + kk])
                       | ((unsigned int)(unsigned char)qQ[(mt*4+1)*HIDDEN + off + kk] << 8)
                       | ((unsigned int)(unsigned char)qQ[(mt*4+2)*HIDDEN + off + kk] << 16)
                       | ((unsigned int)(unsigned char)qQ[(mt*4+3)*HIDDEN + off + kk] << 24);
                pb[kk] = ((unsigned int)(unsigned char)qK[(nt*4+0)*HIDDEN + off + kk])
                       | ((unsigned int)(unsigned char)qK[(nt*4+1)*HIDDEN + off + kk] << 8)
                       | ((unsigned int)(unsigned char)qK[(nt*4+2)*HIDDEN + off + kk] << 16)
                       | ((unsigned int)(unsigned char)qK[(nt*4+3)*HIDDEN + off + kk] << 24);
            }
            c2 = rdcycle(); tc_pack += (c2 - c1);

            c1 = rdcycle();
            for (kk = 0; kk < 64; kk++) npu_wr(0x100u + (unsigned int)(kk << 2), pa[kk]);
            for (kk = 0; kk < 64; kk++) npu_wr(0x200u + (unsigned int)(kk << 2), pb[kk]);
            c2 = rdcycle(); tc_busw += (c2 - c1);

            c1 = rdcycle();
            npu_wr(0x000u, (8u << 1) | 32u | 1u);
            while ((npu_rd(0x004u) & 1u) == 0u) { }
            c2 = rdcycle(); tc_poll += (c2 - c1);

            c1 = rdcycle();
            cw[0] = npu_rd(768u); cw[1] = npu_rd(772u);
            cw[2] = npu_rd(776u); cw[3] = npu_rd(780u);
            c2 = rdcycle(); tc_busr += (c2 - c1);

            c1 = rdcycle();
            for (r = 0; r < 4; r++)
                for (j = 0; j < 4; j++)
                    qS[(mt*4 + r)*S_TOK + nt*4 + j] = (signed char)((cw[r] >> (8*j)) & 0xFFu);
            c2 = rdcycle(); tc_quant += (c2 - c1);
        }
    }
}

// ---------------- softmax rows (scores -> probs, scale 1/128) ----------------
static void attn_softmax(signed char *qS, int e_dot, signed char *qP)
{
    int i, j;
    float s[S_TOK];
    float sc = scale2f(e_dot) * 0.125f;
    float mx, sum, e, p;

    for (i = 0; i < S_TOK; i++) {
        mx = -1e30f;
        for (j = 0; j < S_TOK; j++) {
            s[j] = (float)qS[i*S_TOK + j] * sc;
            if (s[j] > mx) mx = s[j];
        }
        sum = 0.0f;
        for (j = 0; j < S_TOK; j++) {
            e = expf(s[j] - mx);
            s[j] = e;
            sum += e;
        }
        for (j = 0; j < S_TOK; j++) {
            p = s[j] / sum;
            int q = (int)(p * 128.0f + 0.5f);
            if (q > 127) q = 127;
            if (q < 0) q = 0;
            qP[i*S_TOK + j] = (signed char)q;
        }
    }
}

// ---------------- PV: P * V_h ----------------
static void attn_pv_head(const signed char *qP, const signed char *qV, int h,
                         int shift, signed char *qCtx)
{
    int nt, mt, kk, r, j;
    unsigned int c1, c2, cw[4];
    const int off = h * 64;

    c1 = rdcycle();
    npu_wr(0x008u, (unsigned int)shift);
    npu_wr(12u, 0u); npu_wr(16u, 0u); npu_wr(20u, 0u); npu_wr(24u, 0u);
    c2 = rdcycle(); tc_busw += (c2 - c1);

    for (nt = 0; nt < 16; nt++) {
        for (mt = 0; mt < 3; mt++) {
            c1 = rdcycle();
            for (kk = 0; kk < 16; kk++) {
                if (kk < S_TOK) {
                    pa[kk] = ((unsigned int)(unsigned char)qP[(mt*4+0)*S_TOK + kk])
                           | ((unsigned int)(unsigned char)qP[(mt*4+1)*S_TOK + kk] << 8)
                           | ((unsigned int)(unsigned char)qP[(mt*4+2)*S_TOK + kk] << 16)
                           | ((unsigned int)(unsigned char)qP[(mt*4+3)*S_TOK + kk] << 24);
                    pb[kk] = ((unsigned int)(unsigned char)qV[kk*HIDDEN + off + nt*4 + 0])
                           | ((unsigned int)(unsigned char)qV[kk*HIDDEN + off + nt*4 + 1] << 8)
                           | ((unsigned int)(unsigned char)qV[kk*HIDDEN + off + nt*4 + 2] << 16)
                           | ((unsigned int)(unsigned char)qV[kk*HIDDEN + off + nt*4 + 3] << 24);
                }
                else {
                    pa[kk] = 0u; pb[kk] = 0u;
                }
            }
            c2 = rdcycle(); tc_pack += (c2 - c1);

            c1 = rdcycle();
            for (kk = 0; kk < 16; kk++) npu_wr(0x100u + (unsigned int)(kk << 2), pa[kk]);
            for (kk = 0; kk < 16; kk++) npu_wr(0x200u + (unsigned int)(kk << 2), pb[kk]);
            c2 = rdcycle(); tc_busw += (c2 - c1);

            c1 = rdcycle();
            npu_wr(0x000u, (2u << 1) | 32u | 1u);
            while ((npu_rd(0x004u) & 1u) == 0u) { }
            c2 = rdcycle(); tc_poll += (c2 - c1);

            c1 = rdcycle();
            cw[0] = npu_rd(768u); cw[1] = npu_rd(772u);
            cw[2] = npu_rd(776u); cw[3] = npu_rd(780u);
            c2 = rdcycle(); tc_busr += (c2 - c1);

            c1 = rdcycle();
            for (r = 0; r < 4; r++)
                for (j = 0; j < 4; j++)
                    qCtx[(mt*4 + r)*HIDDEN + off + nt*4 + j] = (signed char)((cw[r] >> (8*j)) & 0xFFu);
            c2 = rdcycle(); tc_quant += (c2 - c1);
        }
    }
}

// ---------------- host: residual + LayerNorm + quantize ----------------
static void residual_ln_quant(const signed char *qIn, int e_in,
                              const float *hRes, const float *gamma, const float *beta,
                              int e_out, float *hOut, signed char *qOut)
{
    int i, n;
    float x[HIDDEN];
    float sc_in = scale2f(e_in);
    float sc_out = scale2f(e_out);
    float mean, var, d, inv, y;

    for (i = 0; i < S_TOK; i++) {
        mean = 0.0f;
        for (n = 0; n < HIDDEN; n++) {
            x[n] = (float)qIn[i*HIDDEN + n] * sc_in + hRes[i*HIDDEN + n];
            mean += x[n];
        }
        mean *= (1.0f / (float)HIDDEN);
        var = 0.0f;
        for (n = 0; n < HIDDEN; n++) {
            d = x[n] - mean;
            var += d * d;
        }
        var *= (1.0f / (float)HIDDEN);
        inv = 1.0f / sqrtf(var + 1e-12f);
        for (n = 0; n < HIDDEN; n++) {
            y = (x[n] - mean) * inv * gamma[n] + beta[n];
            hOut[i*HIDDEN + n] = y;
            qOut[i*HIDDEN + n] = clamp127((int)roundf(y / sc_out));
        }
    }
}

// ---------------- host: GELU + quantize ----------------
static void gelu_quant(const signed char *qIn, int e_in, int e_out,
                       signed char *qOut, int n)
{
    int idx;
    float sc_in = scale2f(e_in);
    float sc_out = scale2f(e_out);
    float x, g;
    for (idx = 0; idx < n; idx++) {
        x = (float)qIn[idx] * sc_in;
        g = 0.5f * x * (1.0f + erff(x * 0.70710678f));
        qOut[idx] = clamp127((int)roundf(g / sc_out));
    }
}

// ---------------- host: pooler + classifier head (FP32) ----------------
static int task_head(const float *hCls)
{
    int j, n;
    float pooled[HIDDEN];
    float sum, logit;
    for (j = 0; j < HIDDEN; j++) {
        sum = POOLER_B[j];
        for (n = 0; n < HIDDEN; n++)
            sum += POOLER_W[j*HIDDEN + n] * hCls[n];
        pooled[j] = tanhf(sum);
    }
    logit = CLS_B[0];
    for (n = 0; n < HIDDEN; n++) logit += CLS_W[n] * pooled[n];
    return (int)roundf(logit * 1000.0f);
}

// model activations
static signed char qHidden[S_TOK*HIDDEN];
static signed char qQ[S_TOK*HIDDEN], qK[S_TOK*HIDDEN], qV[S_TOK*HIDDEN];
static signed char qCtx[S_TOK*HIDDEN], qAo[S_TOK*HIDDEN], qOut2[S_TOK*HIDDEN];
static signed char qLN1[S_TOK*HIDDEN];
static signed char qF1[S_TOK*FFN], qG[S_TOK*FFN];
static signed char qS[S_TOK*S_TOK], qP[S_TOK*S_TOK];
static float hFloat[S_TOK*HIDDEN], hAttnLn[S_TOK*HIDDEN];

int main(void)
{
    int i, n, h;
    unsigned int t0, t1, t_start, t_layer;

    for (i = 0; i < S_TOK*HIDDEN; i++) qHidden[i] = EMB_Q[i];
    for (i = 0; i < S_TOK*HIDDEN; i++) hFloat[i] = (float)qHidden[i] * scale2f(E_EMB);

    t_start = rdcycle();
    for (h = 0; h < 2; h++) {
        int li = h;
        t_layer = rdcycle();

        // Q, K, V linears
        linear_gemm(qHidden, HIDDEN, HIDDEN, W_L0_Q, B_L0_Q, SH_L0_Q, 0, qQ);
        linear_gemm(qHidden, HIDDEN, HIDDEN, W_L0_K, B_L0_K, SH_L0_K, 0, qK);
        linear_gemm(qHidden, HIDDEN, HIDDEN, W_L0_V, B_L0_V, SH_L0_V, 0, qV);

        // attention per head
        for (i = 0; i < HEADS; i++) {
            attn_scores_head(qQ, qK, i, SH_L0_DOT, qS);
            t0 = rdcycle();
            attn_softmax(qS, E_L0_DOT, qP);
            t1 = rdcycle(); tc_softmax += (t1 - t0);
            attn_pv_head(qP, qV, i, SH_L0_PV, qCtx);
        }

        // output projection
        linear_gemm(qCtx, HIDDEN, HIDDEN, W_L0_WO, B_L0_WO, SH_L0_WO, 0, qAo);

        // residual + LN1
        t0 = rdcycle();
        residual_ln_quant(qAo, E_L0_AO, hFloat, L0_LN1_W, L0_LN1_B, E_L0_ATTN_LN, hAttnLn, qLN1);
        t1 = rdcycle(); tc_ln += (t1 - t0);

        // FFN W1 (+ hardware GELU LUT)
        t0 = rdcycle();
        load_lut(GELU_LUT_L0);
        t1 = rdcycle(); tc_busw += (t1 - t0);
        linear_gemm(qLN1, HIDDEN, FFN, W_L0_W1, B_L0_W1, SH_L0_W1, 1, qG);

        // FFN W2
        linear_gemm(qG, FFN, HIDDEN, W_L0_W2, B_L0_W2, SH_L0_W2, 0, qOut2);

        // residual + LN2 -> hFloat and qHidden (for next layer)
        t0 = rdcycle();
        residual_ln_quant(qOut2, E_L0_F2, hAttnLn, L0_LN2_W, L0_LN2_B, E_L0_OUT, hFloat, qHidden);
        t1 = rdcycle(); tc_ln += (t1 - t0);

        print_kv("STAGE L0", (int)(rdcycle() - t_layer));

        // ---------- layer 1 (hardcoded names) ----------
        t_layer = rdcycle();
        linear_gemm(qHidden, HIDDEN, HIDDEN, W_L1_Q, B_L1_Q, SH_L1_Q, 0, qQ);
        linear_gemm(qHidden, HIDDEN, HIDDEN, W_L1_K, B_L1_K, SH_L1_K, 0, qK);
        linear_gemm(qHidden, HIDDEN, HIDDEN, W_L1_V, B_L1_V, SH_L1_V, 0, qV);
        for (i = 0; i < HEADS; i++) {
            attn_scores_head(qQ, qK, i, SH_L1_DOT, qS);
            t0 = rdcycle();
            attn_softmax(qS, E_L1_DOT, qP);
            t1 = rdcycle(); tc_softmax += (t1 - t0);
            attn_pv_head(qP, qV, i, SH_L1_PV, qCtx);
        }
        linear_gemm(qCtx, HIDDEN, HIDDEN, W_L1_WO, B_L1_WO, SH_L1_WO, 0, qAo);
        t0 = rdcycle();
        residual_ln_quant(qAo, E_L1_AO, hFloat, L1_LN1_W, L1_LN1_B, E_L1_ATTN_LN, hAttnLn, qLN1);
        t1 = rdcycle(); tc_ln += (t1 - t0);
        t0 = rdcycle();
        load_lut(GELU_LUT_L1);
        t1 = rdcycle(); tc_busw += (t1 - t0);
        linear_gemm(qLN1, HIDDEN, FFN, W_L1_W1, B_L1_W1, SH_L1_W1, 1, qG);
        linear_gemm(qG, FFN, HIDDEN, W_L1_W2, B_L1_W2, SH_L1_W2, 0, qOut2);
        t0 = rdcycle();
        residual_ln_quant(qOut2, E_L1_F2, hAttnLn, L1_LN2_W, L1_LN2_B, E_L1_OUT, hFloat, qHidden);
        t1 = rdcycle(); tc_ln += (t1 - t0);
        print_kv("STAGE L1", (int)(rdcycle() - t_layer));
        break;
    }

    t0 = rdcycle();
    {
        int logit_m = task_head(hFloat);
        t1 = rdcycle(); tc_head += (t1 - t0);
        print_kv("LOGIT_M", logit_m);
    }
    t1 = rdcycle();
    print_kv("CAT total", (int)(t1 - t_start));
    print_kv("CAT pack", (int)tc_pack);
    print_kv("CAT busw", (int)tc_busw);
    print_kv("CAT poll", (int)tc_poll);
    print_kv("CAT busr", (int)tc_busr);
    print_kv("CAT softmax", (int)tc_softmax);
    print_kv("CAT ln", (int)tc_ln);
    print_kv("CAT gelu", (int)tc_gelu);
    print_kv("CAT quant", (int)tc_quant);
    print_kv("CAT head", (int)tc_head);
    print_kv("HW cycles", (int)HW_CYCLES);
    print_kv("HW npurun", (int)HW_NPURUN);
    print_kv("HW starts", (int)HW_STARTS);
    print_kv("HW axi_w", (int)HW_AXIW);
    print_kv("HW axi_r", (int)HW_AXIR);

    EXIT_REG = 0u;
    while (1) { }
}
