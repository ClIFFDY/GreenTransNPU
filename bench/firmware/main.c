// One Transformer encoder layer benchmark running on picorv32 + NPU (soc_sim_top).
// Model: S=4, D=8, heads=2, head_dim=4, FFN=32 (integer-only host ops)
// GEMMs are executed by the NPU via AXI-Lite MMIO; LN/Softmax/GELU/quant run on the CPU.

#define NPU_BASE   0x40000000u
#define EXIT_REG   (*(volatile unsigned int *)0x50000000u)
#define PRINT_REG  (*(volatile unsigned int *)0x50000004u)
#define PUTC_REG   (*(volatile unsigned int *)0x50000030u)
#define HW_CYCLES  (*(volatile unsigned int *)0x50000008u)
#define HW_NPURUN  (*(volatile unsigned int *)0x5000000Cu)
#define HW_STARTS  (*(volatile unsigned int *)0x50000010u)
#define HW_AXIW    (*(volatile unsigned int *)0x50000014u)
#define HW_AXIR    (*(volatile unsigned int *)0x50000018u)
#define HW_DONE    (*(volatile unsigned int *)0x5000001Cu)

#define CTRL   (*(volatile unsigned int *)(NPU_BASE + 0x000u))
#define STATUS (*(volatile unsigned int *)(NPU_BASE + 0x004u))

static inline void npu_wr(unsigned addr, unsigned data)
{
    *(volatile unsigned int *)(NPU_BASE + addr) = data;
}

static inline unsigned npu_rd(unsigned addr)
{
    return *(volatile unsigned int *)(NPU_BASE + addr);
}

static inline unsigned int rdcycle(void)
{
    unsigned int v;
    __asm__ volatile("rdcycle %0" : "=r"(v));
    return v;
}

static void putc_(int c) { PUTC_REG = (unsigned int)c; }

static void puts_(const char *s)
{
    while (*s) putc_(*s++);
}

static void print_uint(unsigned int v)
{
    char buf[12];
    int i = 0;
    if (v == 0u) { putc_('0'); return; }
    while (v != 0u) {
        buf[i++] = (char)('0' + (v % 10u));
        v = v / 10u;
    }
    while (i > 0) putc_(buf[--i]);
}

static void print_int(int v)
{
    if (v < 0) { putc_('-'); print_uint((unsigned int)(-v)); }
    else print_uint((unsigned int)v);
}

static void print_kv(const char *k, int v)
{
    puts_(k);
    putc_(' ');
    print_int(v);
    putc_('\n');
}

// ---------------- model data (zero-initialized by _start bss loop) ----------------
static signed char X[4][8], Q[4][8], K[4][8], V[4][8];
static signed char Pq[4][4], Ocat[4][8], Res[4][8], Y[4][8], H[4][32], Y2[4][8];
static signed char Wq[8][8], Wk[8][8], Wv[8][8], Wo[8][8], W1[8][32], W2[32][8];
static signed char Ag[4][64], Bg[64][32];
static int C[4][32];

static unsigned t_pack, t_bus_w, t_poll, t_bus_r;
static unsigned int pa[64], pb[64];
static int tiles_launched;

static signed char clamp8(int v)
{
    if (v > 127) return (signed char)127;
    if (v < -128) return (signed char)(-128);
    return (signed char)v;
}

static int div_round(int v, int d)
{
    if (v >= 0) return (v + d/2) / d;
    return (v - d/2) / d;
}

static int isqrt(int v)
{
    int res = 0;
    int bit = 1 << 15;
    while (bit != 0) {
        if (v >= res + bit) {
            v -= res + bit;
            res = (res >> 1) + bit;
        } else {
            res = res >> 1;
        }
        bit = bit >> 1;
    }
    return res;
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

// Hardware tiled GEMM: C[0:3][0:ndim-1] = Ag[0:3][0:kdim-1] * Bg[0:kdim-1][0:ndim-1]
static void hw_gemm(int ndim, int kdim, int sh, int rl)
{
    int nt, kk, n, jj;
    unsigned t0, t1, t2, t3, t4;
    unsigned int word;
    int j0;
    int b;

    for (nt = 0; nt < (ndim >> 2); nt = nt + 1) {
        tiles_launched = tiles_launched + 1;
        j0 = nt << 2;

        t0 = rdcycle();
        for (kk = 0; kk < kdim; kk = kk + 1) {
            word = ((unsigned int)(unsigned char)Ag[0][kk])
                 | ((unsigned int)(unsigned char)Ag[1][kk] << 8)
                 | ((unsigned int)(unsigned char)Ag[2][kk] << 16)
                 | ((unsigned int)(unsigned char)Ag[3][kk] << 24);
            pa[kk] = word;
        }
        for (kk = 0; kk < kdim; kk = kk + 1) {
            word = ((unsigned int)(unsigned char)Bg[kk][j0])
                 | ((unsigned int)(unsigned char)Bg[kk][j0+1] << 8)
                 | ((unsigned int)(unsigned char)Bg[kk][j0+2] << 16)
                 | ((unsigned int)(unsigned char)Bg[kk][j0+3] << 24);
            pb[kk] = word;
        }
        t1 = rdcycle();
        npu_wr(0x1800u, 2u);
        for (kk = 0; kk < kdim; kk = kk + 1)
            npu_wr(0x000u + ((unsigned int)kk << 2), pa[kk]);
        for (kk = 0; kk < kdim; kk = kk + 1)
            npu_wr(0x200u + ((unsigned int)kk << 2), pb[kk]);
        t2 = rdcycle();

        sched_i(3u, 0u, 0x20008u, (((unsigned int)rl & 1u) << 5) | ((unsigned int)sh & 31u), 0u);
        sched_m(2u, 0u, 0x22000u, 0x20040u, (unsigned int)(kdim - 1), 0u);
        sched_m(2u, 0u, 0x22200u, 0x20044u, (unsigned int)(kdim - 1), 0u);
        sched_i(3u, 0u, 0x20000u, (((unsigned int)(kdim >> 3)) << 1) | 33u, 0u);
        sched_i(4u, 0u, 0x00000u, 1u, 0u);
        sched_m(2u, 2u, 0x20300u, 0x22400u, 3u, 0u);
        sched_i(5u, 0u, 0x00000u, 0u, 0u);
        while ((npu_rd(0x1804u) & 1u) == 0u) { }
        t3 = rdcycle();
        for (n = 0; n < 4; n = n + 1) {
            word = npu_rd(0x400u + ((unsigned int)n << 2));
            for (jj = 0; jj < 4; jj = jj + 1) {
                b = (int)((word >> (jj * 8)) & 0xffu);
                if (b & 0x80) b = b - 256;
                C[n][j0 + jj] = b;
            }
        }
        t4 = rdcycle();
        t_pack  = t_pack  + (t1 - t0);
        t_bus_w = t_bus_w + (t2 - t1);
        t_poll  = t_poll  + (t3 - t2);
        t_bus_r = t_bus_r + (t4 - t3);
    }
}

static void layernorm(signed char in[4][8], signed char out[4][8])
{
    int i, n;
    int sum, mean, var, d, sd, v;
    for (i = 0; i < 4; i = i + 1) {
        sum = 0;
        for (n = 0; n < 8; n = n + 1) sum = sum + in[i][n];
        mean = sum >> 3;
        var = 0;
        for (n = 0; n < 8; n = n + 1) {
            d = in[i][n] - mean;
            var = var + d * d;
        }
        var = var >> 3;
        sd = isqrt(var + 1);
        for (n = 0; n < 8; n = n + 1) {
            v = ((in[i][n] - mean) * 16) / sd;
            out[i][n] = clamp8(v);
        }
    }
}

static int gelu_approx(int x)
{
    if (x <= -4) return 0;
    if (x >= 4) return x;
    return (x * (x + 4)) >> 3;
}

int main(void)
{
    int i, j, k, h;
    unsigned t0, t1, stage_start;
    unsigned st_init, st_qkv, st_scores, st_softmax, st_pv, st_out, st_ln1;
    unsigned st_w1, st_gelu, st_w2, st_ln2, st_total;

    stage_start = rdcycle();
    t0 = stage_start;

    // ---- init weights / input ----
    for (k = 0; k < 8; k = k + 1) {
        for (j = 0; j < 8; j = j + 1) {
            Wq[k][j] = clamp8(((k*3 + j*5) % 3) - 1);
            Wk[k][j] = clamp8(((k*5 + j*7) % 3) - 1);
            Wv[k][j] = clamp8(((k*7 + j*3) % 3) - 1);
            Wo[k][j] = clamp8(((k*2 + j*5) % 3) - 1);
        }
    }
    for (k = 0; k < 8; k = k + 1)
        for (j = 0; j < 32; j = j + 1)
            W1[k][j] = clamp8(((k*7 + j*11) % 3) - 1);
    for (k = 0; k < 32; k = k + 1)
        for (j = 0; j < 8; j = j + 1)
            W2[k][j] = clamp8(((k*3 + j*5) % 3) - 1);
    for (i = 0; i < 4; i = i + 1)
        for (j = 0; j < 8; j = j + 1)
            X[i][j] = clamp8(((i*5 + j*3) % 5) - 2);
    X[0][0] = 3;
    X[1][3] = -2;
    t1 = rdcycle();
    st_init = t1 - t0;

    // ---- Q = X Wq, K = X Wk, V = X Wv ----
    t0 = t1;
    for (i = 0; i < 4; i = i + 1)
        for (k = 0; k < 8; k = k + 1)
            Ag[i][k] = X[i][k];
    for (k = 0; k < 8; k = k + 1)
        for (j = 0; j < 8; j = j + 1)
            Bg[k][j] = Wq[k][j];
    hw_gemm(8, 8, 0, 0);
    for (i = 0; i < 4; i = i + 1)
        for (j = 0; j < 8; j = j + 1)
            Q[i][j] = clamp8(C[i][j]);

    for (i = 0; i < 4; i = i + 1)
        for (k = 0; k < 8; k = k + 1)
            Ag[i][k] = X[i][k];
    for (k = 0; k < 8; k = k + 1)
        for (j = 0; j < 8; j = j + 1)
            Bg[k][j] = Wk[k][j];
    hw_gemm(8, 8, 0, 0);
    for (i = 0; i < 4; i = i + 1)
        for (j = 0; j < 8; j = j + 1)
            K[i][j] = clamp8(C[i][j]);

    for (i = 0; i < 4; i = i + 1)
        for (k = 0; k < 8; k = k + 1)
            Ag[i][k] = X[i][k];
    for (k = 0; k < 8; k = k + 1)
        for (j = 0; j < 8; j = j + 1)
            Bg[k][j] = Wv[k][j];
    hw_gemm(8, 8, 0, 0);
    for (i = 0; i < 4; i = i + 1)
        for (j = 0; j < 8; j = j + 1)
            V[i][j] = clamp8(C[i][j]);
    t1 = rdcycle();
    st_qkv = t1 - t0;

    st_scores = 0; st_softmax = 0; st_pv = 0;
    for (h = 0; h < 2; h = h + 1) {
        int jj, kk, mx, d, wsum, w[4], t, sm;
        // ---- scores = Q_h * K_h^T ----
        t0 = rdcycle();
        for (i = 0; i < 4; i = i + 1)
            for (kk = 0; kk < 8; kk = kk + 1)
                Ag[i][kk] = (kk < 4) ? Q[i][h*4+kk] : (signed char)0;
        for (kk = 0; kk < 8; kk = kk + 1)
            for (jj = 0; jj < 4; jj = jj + 1)
                Bg[kk][jj] = (kk < 4) ? K[jj][h*4+kk] : (signed char)0;
        hw_gemm(4, 8, 4, 0);
        t1 = rdcycle();
        st_scores = st_scores + (t1 - t0);

        // ---- softmax on C[4][4] (C already requantized by shift=4), scale 64 ----
        t0 = rdcycle();
        for (i = 0; i < 4; i = i + 1) {
            mx = C[i][0];
            for (jj = 1; jj < 4; jj = jj + 1)
                if (C[i][jj] > mx) mx = C[i][jj];
            wsum = 0;
            for (jj = 0; jj < 4; jj = jj + 1) {
                d = C[i][jj] - mx;      // <= 0
                t = d;                  // already scaled by shift=4
                if (t < -8) w[jj] = 0;
                else w[jj] = 1 << (8 + t);
                wsum = wsum + w[jj];
            }
            if (wsum == 0) wsum = 1;
            for (jj = 0; jj < 4; jj = jj + 1) {
                sm = (w[jj] * 64 + (wsum >> 1)) / wsum;
                Pq[i][jj] = clamp8(sm);
            }
        }
        t1 = rdcycle();
        st_softmax = st_softmax + (t1 - t0);
        // ---- O_h = P * V_h ----
        t0 = rdcycle();
        for (i = 0; i < 4; i = i + 1)
            for (kk = 0; kk < 8; kk = kk + 1)
                Ag[i][kk] = (kk < 4) ? Pq[i][kk] : (signed char)0;
        for (kk = 0; kk < 8; kk = kk + 1)
            for (jj = 0; jj < 4; jj = jj + 1)
                Bg[kk][jj] = (kk < 4) ? V[kk][h*4+jj] : (signed char)0;
        hw_gemm(4, 8, 6, 0);
        for (i = 0; i < 4; i = i + 1)
            for (jj = 0; jj < 4; jj = jj + 1)
                Ocat[i][h*4+jj] = clamp8(C[i][jj]);
        t1 = rdcycle();
        st_pv = st_pv + (t1 - t0);
    }

    // ---- output projection + residual ----
    t0 = rdcycle();
    for (i = 0; i < 4; i = i + 1)
        for (k = 0; k < 8; k = k + 1)
            Ag[i][k] = Ocat[i][k];
    for (k = 0; k < 8; k = k + 1)
        for (j = 0; j < 8; j = j + 1)
            Bg[k][j] = Wo[k][j];
    hw_gemm(8, 8, 0, 0);
    for (i = 0; i < 4; i = i + 1)
        for (j = 0; j < 8; j = j + 1)
            Res[i][j] = clamp8(C[i][j] + X[i][j]);
    t1 = rdcycle();
    st_out = t1 - t0;

    // ---- LayerNorm 1 ----
    t0 = rdcycle();
    layernorm(Res, Y);
    t1 = rdcycle();
    st_ln1 = t1 - t0;

    // ---- FFN W1 ----
    t0 = rdcycle();
    for (i = 0; i < 4; i = i + 1)
        for (k = 0; k < 8; k = k + 1)
            Ag[i][k] = Y[i][k];
    for (k = 0; k < 8; k = k + 1)
        for (j = 0; j < 32; j = j + 1)
            Bg[k][j] = W1[k][j];
    hw_gemm(32, 8, 0, 0);
    t1 = rdcycle();
    st_w1 = t1 - t0;

    // ---- GELU ----
    t0 = rdcycle();
    for (i = 0; i < 4; i = i + 1)
        for (j = 0; j < 32; j = j + 1)
            H[i][j] = clamp8(gelu_approx(C[i][j]));
    t1 = rdcycle();
    st_gelu = t1 - t0;

    // ---- FFN W2 ----
    t0 = rdcycle();
    for (i = 0; i < 4; i = i + 1)
        for (k = 0; k < 32; k = k + 1)
            Ag[i][k] = H[i][k];
    for (k = 0; k < 32; k = k + 1)
        for (j = 0; j < 8; j = j + 1)
            Bg[k][j] = W2[k][j];
    hw_gemm(8, 32, 3, 0);
    for (i = 0; i < 4; i = i + 1)
        for (j = 0; j < 8; j = j + 1)
            Res[i][j] = clamp8(Y[i][j] + clamp8(C[i][j]));
    t1 = rdcycle();
    st_w2 = t1 - t0;

    // ---- LayerNorm 2 ----
    t0 = rdcycle();
    layernorm(Res, Y2);
    t1 = rdcycle();
    st_ln2 = t1 - t0;
    st_total = t1 - stage_start;

    // ---- report ----
    puts_("STAGE init "); print_int(st_init); putc_('\n');
    puts_("STAGE qkv "); print_int(st_qkv); putc_('\n');
    puts_("STAGE attn_scores "); print_int(st_scores); putc_('\n');
    puts_("STAGE softmax "); print_int(st_softmax); putc_('\n');
    puts_("STAGE attn_pv "); print_int(st_pv); putc_('\n');
    puts_("STAGE out_proj "); print_int(st_out); putc_('\n');
    puts_("STAGE layernorm1 "); print_int(st_ln1); putc_('\n');
    puts_("STAGE ffn_w1 "); print_int(st_w1); putc_('\n');
    puts_("STAGE gelu "); print_int(st_gelu); putc_('\n');
    puts_("STAGE ffn_w2 "); print_int(st_w2); putc_('\n');
    puts_("STAGE layernorm2 "); print_int(st_ln2); putc_('\n');
    puts_("STAGE total "); print_int((int)st_total); putc_('\n');
    puts_("CAT pack "); print_int((int)t_pack); putc_('\n');
    puts_("CAT bus_w "); print_int((int)t_bus_w); putc_('\n');
    puts_("CAT poll "); print_int((int)t_poll); putc_('\n');
    puts_("CAT bus_r "); print_int((int)t_bus_r); putc_('\n');
    puts_("TILES "); print_int(tiles_launched); putc_('\n');
    puts_("HW cycles "); print_int((int)HW_CYCLES); putc_('\n');
    puts_("HW npurun "); print_int((int)HW_NPURUN); putc_('\n');
    puts_("HW starts "); print_int((int)HW_STARTS); putc_('\n');
    puts_("HW axi_w "); print_int((int)HW_AXIW); putc_('\n');
    puts_("HW axi_r "); print_int((int)HW_AXIR); putc_('\n');

    for (i = 0; i < 4; i = i + 1) {
        puts_("Y2 ");
        for (j = 0; j < 8; j = j + 1) {
            print_int((int)Y2[i][j]);
            putc_(' ');
        }
        putc_('\n');
    }

    EXIT_REG = 0u;
    while (1) { }
}
