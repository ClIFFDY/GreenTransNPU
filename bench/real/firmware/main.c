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

static void sched_m(unsigned op, unsigned mode, unsigned src, unsigned dst, unsigned len, unsigned aux)
{
    unsigned int lo, hi;
    lo = ((dst & 0xFFFu) << 20) | ((len & 0x1FFFu) << 7) | (aux & 0x7Fu);
    hi = ((op & 0x1Fu) << 27) | ((mode & 7u) << 24) | ((src & 0x3FFFFu) << 6) | ((dst >> 12) & 0x3Fu);
    npu_wr(0x1000u, lo);
    npu_wr(0x1004u, hi);
}

static void sched_i(unsigned op, unsigned mode, unsigned addr, unsigned imm, unsigned aux)
{
    unsigned int lo, hi;
    lo = ((imm & 0x03FFFFFFu) << 6) | (aux & 0x3Fu);
    hi = ((op & 0x1Fu) << 27) | ((mode & 7u) << 24) | ((addr & 0x3FFFFu) << 6) | ((imm >> 26) & 0x3Fu);
    npu_wr(0x1000u, lo);
    npu_wr(0x1004u, hi);
}

static void sched_wait(void)
{
    while ((npu_rd(0x1804u) & 1u) == 0u) { }
}

static void sched_clear(void)
{
    npu_wr(0x1800u, 2u);
}

static void load_lut(const unsigned int *lut)
{
    int i;
    for (i = 0; i < 64; i++)
        npu_wr(0x400u + (unsigned int)(i << 2), lut[i]);
    sched_m(2u, 1u, 0x22400u, 0x20400u, 63u, 0u);
    sched_i(5u, 0u, 0x00000u, 0u, 0u);
    sched_wait();
    sched_clear();
}

#define NPU_UB_W_BASE 0x10000u

static void load_weight_to_ub(const unsigned int *wp, int nwords, int track)
{
    int done = 0;
    int cw, i;
    unsigned int c1, c2;

    while (done < nwords) {
        cw = nwords - done;
        if (cw > 1024) cw = 1024;
        c1 = rdcycle();
        for (i = 0; i < cw; i++)
            npu_wr((unsigned int)(i << 2), wp[done + i]);
        sched_m(1u, 0u, 0x22000u,
                NPU_UB_W_BASE + (unsigned int)(done << 2),
                (unsigned int)((cw >> 2) - 1), 0u);
        sched_i(5u, 0u, 0x00000u, 0u, 0u);
        c2 = rdcycle(); if(track) tc_busw += (c2 - c1);
        c1 = rdcycle();
        sched_wait();
        sched_clear();
        c2 = rdcycle(); if(track) tc_poll += (c2 - c1);
        done += cw;
    }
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
    unsigned int word;

    c1 = rdcycle();
    npu_wr(0x1808u, (unsigned int)kin);
    sched_i(3u, 0u, 0x20008u, ((unsigned int)shift & 31u) | (((unsigned int)act & 1u) << 6), 0u);
    c2 = rdcycle(); tc_busw += (c2 - c1);

    load_weight_to_ub(wp, nt_n * kb_n * 64, 1);

    for (mt = 0; mt < mt_n; mt++) {
        // Stage 4 raw rows into mailbox [0x000..], row stride = kin bytes.
        c1 = rdcycle();
        for (r = 0; r < 4; r++) {
            for (kk = 0; kk < (kin >> 2); kk++) {
                word = (unsigned int)(unsigned char)qX[(mt*4 + r)*kin + kk*4 + 0]
                     | ((unsigned int)(unsigned char)qX[(mt*4 + r)*kin + kk*4 + 1] << 8)
                     | ((unsigned int)(unsigned char)qX[(mt*4 + r)*kin + kk*4 + 2] << 16)
                     | ((unsigned int)(unsigned char)qX[(mt*4 + r)*kin + kk*4 + 3] << 24);
                npu_wr(0x000u + (unsigned int)(r*kin + kk*4), word);
            }
        }
        c2 = rdcycle(); tc_busw += (c2 - c1);

        for (nt = 0; nt < nt_n; nt++) {
            c1 = rdcycle();
            sched_i(3u, 0u, 0x2000Cu, (unsigned int)bias[nt*4 + 0], 0u);
            sched_i(3u, 0u, 0x20010u, (unsigned int)bias[nt*4 + 1], 0u);
            sched_i(3u, 0u, 0x20014u, (unsigned int)bias[nt*4 + 2], 0u);
            sched_i(3u, 0u, 0x20018u, (unsigned int)bias[nt*4 + 3], 0u);
            c2 = rdcycle(); tc_busw += (c2 - c1);

            for (kb = 0; kb < kb_n; kb++) {
                c1 = rdcycle();
                sched_m(6u, 0u, 0x22000u + (unsigned int)(kb << 6), 0x20040u, 63u, 0u);
                sched_m(2u, 0u, NPU_UB_W_BASE + (unsigned int)(((nt*kb_n + kb) << 8)),
                        0x20044u, 63u, 0u);
                sched_i(3u, 0u, 0x20000u, (8u << 1) | ((kb == kb_n - 1) ? 32u : 0u) | 1u, 0u);
                sched_i(4u, 0u, 0x00000u, 1u, 0u);
                if (kb == kb_n - 1) {
                    sched_m(2u, 2u, 0x20300u, 0x22900u, 3u, 0u);
                }
                sched_i(5u, 0u, 0x00000u, 0u, 0u);
                c2 = rdcycle(); tc_busw += (c2 - c1);

                c1 = rdcycle();
                sched_wait();
                sched_clear();
                c2 = rdcycle(); tc_poll += (c2 - c1);
            }
            c1 = rdcycle();
            cw[0] = npu_rd(0x900u); cw[1] = npu_rd(0x904u);
            cw[2] = npu_rd(0x908u); cw[3] = npu_rd(0x90Cu);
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
    int nt, mt, r, w, j;
    unsigned int c1, c2, cw[4], word;
    const int off = h * 64;

    c1 = rdcycle();
    npu_wr(0x1808u, (unsigned int)HIDDEN);
    sched_i(3u, 0u, 0x20008u, (unsigned int)shift, 0u);
    sched_i(3u, 0u, 0x2000Cu, 0u, 0u);
    sched_i(3u, 0u, 0x20010u, 0u, 0u);
    sched_i(3u, 0u, 0x20014u, 0u, 0u);
    sched_i(3u, 0u, 0x20018u, 0u, 0u);
    c2 = rdcycle(); tc_busw += (c2 - c1);

    // Stage raw qQ at mailbox 0x000 and qK at 0x600 (both 12x128 int8).
    c1 = rdcycle();
    for (r = 0; r < S_TOK; r++) {
        for (w = 0; w < 32; w++) {
            word = (unsigned int)(unsigned char)qQ[r*HIDDEN + 4*w + 0]
                 | ((unsigned int)(unsigned char)qQ[r*HIDDEN + 4*w + 1] << 8)
                 | ((unsigned int)(unsigned char)qQ[r*HIDDEN + 4*w + 2] << 16)
                 | ((unsigned int)(unsigned char)qQ[r*HIDDEN + 4*w + 3] << 24);
            npu_wr(0x000u + (unsigned int)(r*HIDDEN + 4*w), word);
            word = (unsigned int)(unsigned char)qK[r*HIDDEN + 4*w + 0]
                 | ((unsigned int)(unsigned char)qK[r*HIDDEN + 4*w + 1] << 8)
                 | ((unsigned int)(unsigned char)qK[r*HIDDEN + 4*w + 2] << 16)
                 | ((unsigned int)(unsigned char)qK[r*HIDDEN + 4*w + 3] << 24);
            npu_wr(0x600u + (unsigned int)(r*HIDDEN + 4*w), word);
        }
    }
    c2 = rdcycle(); tc_pack += (c2 - c1);

    for (nt = 0; nt < 3; nt++) {
        for (mt = 0; mt < 3; mt++) {
            c1 = rdcycle();
            sched_m(6u, 0u, 0x22000u + (unsigned int)(mt*4*HIDDEN + off), 0x20040u, 63u, 0u);
            sched_m(6u, 0u, 0x22600u + (unsigned int)(nt*4*HIDDEN + off), 0x20044u, 63u, 0u);
            sched_i(3u, 0u, 0x20000u, (8u << 1) | 32u | 1u, 0u);
            sched_i(4u, 0u, 0x00000u, 1u, 0u);
            sched_m(2u, 2u, 0x20300u, 0x22C00u, 3u, 0u);
            sched_i(5u, 0u, 0x00000u, 0u, 0u);
            c2 = rdcycle(); tc_busw += (c2 - c1);

            c1 = rdcycle();
            sched_wait();
            sched_clear();
            c2 = rdcycle(); tc_poll += (c2 - c1);

            c1 = rdcycle();
            cw[0] = npu_rd(0xC00u); cw[1] = npu_rd(0xC04u);
            cw[2] = npu_rd(0xC08u); cw[3] = npu_rd(0xC0Cu);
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
    int i, w;
    unsigned int word;
    int shift = 7 + e_dot;
    unsigned int cfg = ((unsigned int)S_TOK << 8) | ((unsigned int)shift & 15u);

    for (i = 0; i < S_TOK; i = i + 1) {
        // Stage 12-byte row (+ 4 zero padding bytes) into mailbox word 0.
        for (w = 0; w < 4; w = w + 1) {
            word = 0u;
            if (w < 3) {
                word = (unsigned int)(unsigned char)qS[i*S_TOK + 4*w + 0]
                     | ((unsigned int)(unsigned char)qS[i*S_TOK + 4*w + 1] << 8)
                     | ((unsigned int)(unsigned char)qS[i*S_TOK + 4*w + 2] << 16)
                     | ((unsigned int)(unsigned char)qS[i*S_TOK + 4*w + 3] << 24);
            }
            npu_wr(0x000u + (unsigned int)(w << 2), word);
        }
        // mailbox word0 -> vec Q_IN word0
        sched_m(1u, 0u, 0x22000u, 0x21000u, 0u, 0u);
        // SHIFT_CFG: a_in=shift, b_in=0, row_len=S_TOK
        sched_i(3u, 0u, 0x21500u, cfg, 0u);
        // CTRL: op=SOFTMAX (bit3), flags=0
        sched_i(3u, 0u, 0x21510u, 8u, 0u);
        // wait vec irq (evt[1])
        sched_i(4u, 0u, 0x00000u, 2u, 0u);
        // vec Q_OUT word0 -> mailbox word 2 (offset 0x020)
        sched_m(1u, 0u, 0x21480u, 0x22020u, 0u, 0u);
        sched_i(5u, 0u, 0x00000u, 0u, 0u);
        sched_wait();
        sched_clear();
        for (w = 0; w < 3; w = w + 1) {
            word = npu_rd(0x020u + (unsigned int)(w << 2));
            qP[i*S_TOK + 4*w + 0] = (signed char)(word & 0xFFu);
            qP[i*S_TOK + 4*w + 1] = (signed char)((word >> 8) & 0xFFu);
            qP[i*S_TOK + 4*w + 2] = (signed char)((word >> 16) & 0xFFu);
            qP[i*S_TOK + 4*w + 3] = (signed char)((word >> 24) & 0xFFu);
        }
    }
}
// ---------------- PV: P * V_h ----------------
static void attn_pv_head(const signed char *qP, const signed char *qV, int h,
                         int shift, signed char *qCtx)
{
    int nt, mt, r, c, w, j;
    unsigned int c1, c2, cw[4], word;
    unsigned char bv;
    const int off = h * 64;

    c1 = rdcycle();
    npu_wr(0x1808u, 16u);
    sched_i(3u, 0u, 0x20008u, (unsigned int)shift, 0u);
    sched_i(3u, 0u, 0x2000Cu, 0u, 0u);
    sched_i(3u, 0u, 0x20010u, 0u, 0u);
    sched_i(3u, 0u, 0x20014u, 0u, 0u);
    sched_i(3u, 0u, 0x20018u, 0u, 0u);
    c2 = rdcycle(); tc_busw += (c2 - c1);

    // Stage padded P (12x16) at mailbox 0x000 and Vt (64x16) at 0x100.
    c1 = rdcycle();
    for (r = 0; r < S_TOK; r++) {
        for (w = 0; w < 4; w++) {
            word = 0u;
            for (j = 0; j < 4; j++) {
                int k = w*4 + j;
                bv = (k < S_TOK) ? (unsigned char)qP[r*S_TOK + k] : (unsigned char)0;
                word |= ((unsigned int)bv) << (8*j);
            }
            npu_wr(0x000u + (unsigned int)(r*16 + w*4), word);
        }
    }
    for (c = 0; c < 64; c++) {
        for (w = 0; w < 4; w++) {
            word = 0u;
            for (j = 0; j < 4; j++) {
                int k = w*4 + j;
                bv = (k < S_TOK) ? (unsigned char)qV[k*HIDDEN + off + c] : (unsigned char)0;
                word |= ((unsigned int)bv) << (8*j);
            }
            npu_wr(0x100u + (unsigned int)(c*16 + w*4), word);
        }
    }
    c2 = rdcycle(); tc_pack += (c2 - c1);

    for (nt = 0; nt < 16; nt++) {
        for (mt = 0; mt < 3; mt++) {
            c1 = rdcycle();
            sched_m(6u, 0u, 0x22000u + (unsigned int)(mt*4*16), 0x20040u, 15u, 0u);
            sched_m(6u, 0u, 0x22100u + (unsigned int)(nt*4*16), 0x20044u, 15u, 0u);
            sched_i(3u, 0u, 0x20000u, (2u << 1) | 32u | 1u, 0u);
            sched_i(4u, 0u, 0x00000u, 1u, 0u);
            sched_m(2u, 2u, 0x20300u, 0x22500u, 3u, 0u);
            sched_i(5u, 0u, 0x00000u, 0u, 0u);
            c2 = rdcycle(); tc_busw += (c2 - c1);

            c1 = rdcycle();
            sched_wait();
            sched_clear();
            c2 = rdcycle(); tc_poll += (c2 - c1);

            c1 = rdcycle();
            cw[0] = npu_rd(0x500u); cw[1] = npu_rd(0x504u);
            cw[2] = npu_rd(0x508u); cw[3] = npu_rd(0x50Cu);
            c2 = rdcycle(); tc_busr += (c2 - c1);

            c1 = rdcycle();
            for (r = 0; r < 4; r++)
                for (j = 0; j < 4; j++)
                    qCtx[(mt*4 + r)*HIDDEN + off + nt*4 + j] = (signed char)((cw[r] >> (8*j)) & 0xFFu);
            c2 = rdcycle(); tc_quant += (c2 - c1);
        }
    }
}

// Convert float to signed 16-bit Q10.
static short f2q10(float v)
{
    int x = (int)roundf(v * 1024.0f);
    if (x > 32767) x = 32767;
    if (x < -32768) x = -32768;
    return (short)x;
}

// ---------------- hardware vector: residual + LayerNorm + quantize ----------------
static void residual_ln_quant(const signed char *qIn, int e_in,
                              const short *hRes, const float *gamma, const float *beta,
                              int e_out, short *hOut, signed char *qOut)
{
    int w, i;
    unsigned int word;
    int a_in = 10 + e_in;
    int b_in = 10 + e_out;
    short g0, g1, b0, b1;

    // Write gamma/beta (Q10) to mailbox staging and load them into vector once.
    for (w = 0; w < 64; w = w + 1) {
        g0 = f2q10(gamma[2*w]);
        g1 = f2q10(gamma[2*w + 1]);
        word = (unsigned int)(unsigned short)g0
             | ((unsigned int)(unsigned short)g1 << 16);
        npu_wr(0x180u + (unsigned int)(w << 2), word);
        b0 = f2q10(beta[2*w]);
        b1 = f2q10(beta[2*w + 1]);
        word = (unsigned int)(unsigned short)b0
             | ((unsigned int)(unsigned short)b1 << 16);
        npu_wr(0x280u + (unsigned int)(w << 2), word);
    }
    // Copy gamma/beta to vector and set shift config once per LN call.
    sched_m(1u, 0u, 0x22180u, 0x21180u, 15u, 0u);
    sched_m(1u, 0u, 0x22280u, 0x21280u, 15u, 0u);
    sched_i(3u, 0u, 0x21500u,
            (unsigned int)(((b_in & 15) << 4) | (a_in & 15)), 0u);
    sched_i(5u, 0u, 0x00000u, 0u, 0u);
    sched_wait();
    sched_clear();

    for (i = 0; i < S_TOK; i = i + 1) {
        // Stage qIn row (128 bytes) into mailbox 0x000.
        for (w = 0; w < 32; w = w + 1) {
            word = (unsigned int)(unsigned char)qIn[i*HIDDEN + 4*w + 0]
                 | ((unsigned int)(unsigned char)qIn[i*HIDDEN + 4*w + 1] << 8)
                 | ((unsigned int)(unsigned char)qIn[i*HIDDEN + 4*w + 2] << 16)
                 | ((unsigned int)(unsigned char)qIn[i*HIDDEN + 4*w + 3] << 24);
            npu_wr(0x000u + (unsigned int)(w << 2), word);
        }
        // Stage hRes row (128 x Q10) into mailbox 0x080.
        for (w = 0; w < 64; w = w + 1) {
            word = (unsigned int)(unsigned short)hRes[i*HIDDEN + 2*w]
                 | ((unsigned int)(unsigned short)hRes[i*HIDDEN + 2*w + 1] << 16);
            npu_wr(0x080u + (unsigned int)(w << 2), word);
        }

        // qIn/hRes mailbox -> vec, start, wait vec irq (evt[1]), read outputs back.
        sched_m(1u, 0u, 0x22000u, 0x21000u, 7u, 0u);
        sched_m(1u, 0u, 0x22080u, 0x21080u, 15u, 0u);
        sched_i(3u, 0u, 0x21510u, 7u, 0u);
        sched_i(4u, 0u, 0x00000u, 2u, 0u);
        sched_m(1u, 0u, 0x21380u, 0x22380u, 15u, 0u);
        sched_m(1u, 0u, 0x21480u, 0x22480u, 7u, 0u);
        sched_i(5u, 0u, 0x00000u, 0u, 0u);
        sched_wait();
        sched_clear();

        // Read hOut (Q10) and qOut (int8) from mailbox.
        for (w = 0; w < 64; w = w + 1) {
            word = npu_rd(0x380u + (unsigned int)(w << 2));
            hOut[i*HIDDEN + 2*w] = (short)(word & 0xFFFFu);
            hOut[i*HIDDEN + 2*w + 1] = (short)((word >> 16) & 0xFFFFu);
        }
        for (w = 0; w < 32; w = w + 1) {
            word = npu_rd(0x480u + (unsigned int)(w << 2));
            qOut[i*HIDDEN + 4*w + 0] = (signed char)(word & 0xFFu);
            qOut[i*HIDDEN + 4*w + 1] = (signed char)((word >> 8) & 0xFFu);
            qOut[i*HIDDEN + 4*w + 2] = (signed char)((word >> 16) & 0xFFu);
            qOut[i*HIDDEN + 4*w + 3] = (signed char)((word >> 24) & 0xFFu);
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
static int task_head(const short *hClsQ10)
{
    int i, nt, kb;
    int v;
    int acc;
    int shift_h = 10 + E_HEAD_H;
    unsigned int word;
    signed char hq[HIDDEN];
    signed char pooled[HIDDEN];
    int nwords = (HIDDEN >> 2) * (HIDDEN >> 6) * 64;

    for (i = 0; i < HIDDEN; i++) {
        v = (int)hClsQ10[i];
        v = (v + (1 << (shift_h - 1))) >> shift_h;
        if (v > 127) v = 127;
        if (v < -127) v = -127;
        hq[i] = (signed char)v;
    }

    load_weight_to_ub(W_HEAD_POOL, nwords, 0);
    load_lut(TANH_LUT);

    // Stage packed A words (K=128): row0=hq, rows1..3=0, 2 x 64 words.
    for (kb = 0; kb < 2; kb++) {
        for (i = 0; i < 64; i++) {
            int k = kb*64 + i;
            word = (unsigned int)(unsigned char)hq[k];
            npu_wr(0x000u + (unsigned int)((kb*64 + i) << 2), word);
        }
    }

    // POST_CFG: shift + act_en (tanh LUT)
    sched_i(3u, 0u, 0x20008u, ((unsigned int)SH_HEAD_POOLER & 31u) | 64u, 0u);

    for (nt = 0; nt < (HIDDEN >> 2); nt++) {
        sched_i(3u, 0u, 0x2000Cu, (unsigned int)B_HEAD_POOL[nt*4 + 0], 0u);
        sched_i(3u, 0u, 0x20010u, (unsigned int)B_HEAD_POOL[nt*4 + 1], 0u);
        sched_i(3u, 0u, 0x20014u, (unsigned int)B_HEAD_POOL[nt*4 + 2], 0u);
        sched_i(3u, 0u, 0x20018u, (unsigned int)B_HEAD_POOL[nt*4 + 3], 0u);
        for (kb = 0; kb < 2; kb++) {
            sched_m(2u, 0u, 0x22000u + (unsigned int)(kb << 8), 0x20040u, 63u, 0u);
            sched_m(2u, 0u, NPU_UB_W_BASE + (unsigned int)(((nt*2 + kb) << 8)),
                    0x20044u, 63u, 0u);
            sched_i(3u, 0u, 0x20000u, (8u << 1) | ((kb == 1) ? 32u : 0u) | 1u, 0u);
            sched_i(4u, 0u, 0x00000u, 1u, 0u);
            if (kb == 1) {
                sched_m(2u, 2u, 0x20300u, 0x22200u, 3u, 0u);
            }
            sched_i(5u, 0u, 0x00000u, 0u, 0u);
            sched_wait();
            sched_clear();
        }
        word = npu_rd(0x200u);
        pooled[nt*4 + 0] = (signed char)(word & 0xFFu);
        pooled[nt*4 + 1] = (signed char)((word >> 8) & 0xFFu);
        pooled[nt*4 + 2] = (signed char)((word >> 16) & 0xFFu);
        pooled[nt*4 + 3] = (signed char)((word >> 24) & 0xFFu);
    }

    acc = B_HEAD_CLS[0];
    for (i = 0; i < HIDDEN; i++) {
        acc += (int)pooled[i] * (int)W_HEAD_CLS[i];
    }
    {
        float logit = (float)acc * scale2f(E_HEAD_POOL + E_HEAD_CLS_W);
        return (int)roundf(logit * 1000.0f);
    }
}
// model activations
static signed char qHidden[S_TOK*HIDDEN];
static signed char qQ[S_TOK*HIDDEN], qK[S_TOK*HIDDEN], qV[S_TOK*HIDDEN];
static signed char qCtx[S_TOK*HIDDEN], qAo[S_TOK*HIDDEN], qOut2[S_TOK*HIDDEN];
static signed char qLN1[S_TOK*HIDDEN];
static signed char qF1[S_TOK*FFN], qG[S_TOK*FFN];
static signed char qS[S_TOK*S_TOK], qP[S_TOK*S_TOK];
static short hQ10[S_TOK*HIDDEN], hAttnQ10[S_TOK*HIDDEN];

int main(void)
{
    int i, n, h;
    unsigned int t0, t1, t_start, t_layer;

    for (i = 0; i < S_TOK*HIDDEN; i++) qHidden[i] = EMB_Q[i];
    for (i = 0; i < S_TOK*HIDDEN; i++) hQ10[i] = f2q10((float)qHidden[i] * scale2f(E_EMB));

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
        residual_ln_quant(qAo, E_L0_AO, hQ10, L0_LN1_W, L0_LN1_B, E_L0_ATTN_LN, hAttnQ10, qLN1);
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
        residual_ln_quant(qOut2, E_L0_F2, hAttnQ10, L0_LN2_W, L0_LN2_B, E_L0_OUT, hQ10, qHidden);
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
        residual_ln_quant(qAo, E_L1_AO, hQ10, L1_LN1_W, L1_LN1_B, E_L1_ATTN_LN, hAttnQ10, qLN1);
        t1 = rdcycle(); tc_ln += (t1 - t0);
        t0 = rdcycle();
        load_lut(GELU_LUT_L1);
        t1 = rdcycle(); tc_busw += (t1 - t0);
        linear_gemm(qLN1, HIDDEN, FFN, W_L1_W1, B_L1_W1, SH_L1_W1, 1, qG);
        linear_gemm(qG, FFN, HIDDEN, W_L1_W2, B_L1_W2, SH_L1_W2, 0, qOut2);
        t0 = rdcycle();
        residual_ln_quant(qOut2, E_L1_F2, hAttnQ10, L1_LN2_W, L1_LN2_B, E_L1_OUT, hQ10, qHidden);
        t1 = rdcycle(); tc_ln += (t1 - t0);
        print_kv("STAGE L1", (int)(rdcycle() - t_layer));
        break;
    }

    t0 = rdcycle();
    {
        int logit_m = task_head(hQ10);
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
