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

volatile unsigned int npu_done_flag;
static unsigned int tc_pack, tc_busw, tc_poll, tc_busr;
static unsigned int tc_softmax, tc_ln, tc_gelu, tc_quant, tc_head;
static unsigned int tc_axi_w_weight, tc_wait_weight;
static unsigned int tc_init_axi, tc_init_wait;
static unsigned int tc_axi_w_cfg, tc_gemm_wait, tc_attn_wait, tc_pv_wait, tc_lut;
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

typedef unsigned int u32_alias __attribute__((may_alias));
static unsigned int prog_idx;

static void sched_inst_wr(unsigned int lo, unsigned int hi)
{
    npu_wr(0x1000u + (prog_idx << 3), lo);
    npu_wr(0x1004u + (prog_idx << 3), hi);
    prog_idx++;
}

static void sched_m(unsigned op, unsigned mode, unsigned src, unsigned dst, unsigned len, unsigned aux)
{
    unsigned int lo, hi;
    lo = ((dst & 0xFFFu) << 20) | ((len & 0x1FFFu) << 7) | (aux & 0x7Fu);
    hi = ((op & 0x1Fu) << 27) | ((mode & 7u) << 24) | ((src & 0x3FFFFu) << 6) | ((dst >> 12) & 0x3Fu);
    sched_inst_wr(lo, hi);
}

static void sched_i(unsigned op, unsigned mode, unsigned addr, unsigned imm, unsigned aux)
{
    unsigned int lo, hi;
    lo = ((imm & 0x03FFFFFFu) << 6) | (aux & 0x3Fu);
    hi = ((op & 0x1Fu) << 27) | ((mode & 7u) << 24) | ((addr & 0x3FFFFu) << 6) | ((imm >> 26) & 0x3Fu);
    sched_inst_wr(lo, hi);
}

static void sched_wait(void)
{
    npu_wr(0x180Cu, 0u);
    npu_wr(0x1800u, 1u);
    while (npu_done_flag == 0u) { }
    npu_done_flag = 0u;
}

static void sched_clear(void)
{
    npu_wr(0x1800u, 2u);
    prog_idx = 0u;
}

// ---------------- microcode assembler for scheduler loops ----------------
#define CODE_MAX 256
static unsigned int code_lo[CODE_MAX], code_hi[CODE_MAX];
static int code_len;
static unsigned int g_init_pc, g_reset_pc, g_body_pc, g_bias_pc[16];
static unsigned int g_bbase_pc;
static unsigned int micro_words[1024];

static int code_emit(unsigned int lo, unsigned int hi)
{
    int pc = code_len;
    code_lo[pc] = lo;
    code_hi[pc] = hi;
    code_len++;
    return pc;
}

static int emit_m(unsigned op, unsigned mode, unsigned src, unsigned dst, unsigned len, unsigned aux)
{
    unsigned int lo, hi;
    lo = ((dst & 0xFFFu) << 20) | ((len & 0x1FFFu) << 7) | (aux & 0x7Fu);
    hi = ((op & 0x1Fu) << 27) | ((mode & 7u) << 24) | ((src & 0x3FFFFu) << 6) | ((dst >> 12) & 0x3Fu);
    return code_emit(lo, hi);
}

static int emit_i(unsigned op, unsigned mode, unsigned addr, unsigned imm, unsigned aux)
{
    unsigned int lo, hi;
    lo = ((imm & 0x03FFFFFFu) << 6) | (aux & 0x3Fu);
    hi = ((op & 0x1Fu) << 27) | ((mode & 7u) << 24) | ((addr & 0x3FFFFu) << 6) | ((imm >> 26) & 0x3Fu);
    return code_emit(lo, hi);
}

static int emit_alu_i(unsigned op, unsigned rd, unsigned rs1, unsigned imm)
{
    unsigned int lo, hi;
    lo = (imm & 0x3FFFu) << 18;
    hi = ((imm >> 14) & 0x3FFFFu) | ((rs1 & 7u) << 21) | ((rd & 7u) << 24) | ((op & 0x1Fu) << 27);
    return code_emit(lo, hi);
}

static int emit_alu_r(unsigned op, unsigned rd, unsigned rs1, unsigned rs2)
{
    unsigned int hi;
    hi = ((rs2 & 7u) << 18) | ((rs1 & 7u) << 21) | ((rd & 7u) << 24) | ((op & 0x1Fu) << 27);
    return code_emit(0u, hi);
}

static int emit_branch(unsigned op, unsigned rs1, unsigned rs2, int offset)
{
    unsigned int imm = (unsigned int)offset;
    unsigned int lo, hi;
    lo = (imm & 0x3FFFu) << 18;
    hi = ((imm >> 14) & 0x3FFFFu) | ((rs2 & 7u) << 18) | ((rs1 & 7u) << 21) | ((op & 0x1Fu) << 27);
    return code_emit(lo, hi);
}

static void patch_jal(int pc, int offset)
{
    unsigned int imm = (unsigned int)offset;
    code_lo[pc] = (imm & 0x3FFFu) << 18;
    code_hi[pc] = ((imm >> 14) & 0x3FFFFu) | (24u << 27);
}

static void patch_branch_at(int pc, unsigned op, unsigned rs1, unsigned rs2, int target)
{
    unsigned int imm = (unsigned int)(target - pc);
    code_lo[pc] = (imm & 0x3FFFu) << 18;
    code_hi[pc] = ((imm >> 14) & 0x3FFFFu) | ((rs2 & 7u) << 18)
                | ((rs1 & 7u) << 21) | ((op & 0x1Fu) << 27);
}

static int emit_csr(unsigned funct3, unsigned rd, unsigned rs1z, unsigned addr)
{
    unsigned int hi;
    hi = (25u << 27) | ((funct3 & 7u) << 24) | ((rd & 7u) << 21)
       | ((rs1z & 0x1Fu) << 16) | ((addr & 0xFFFu) << 4);
    return code_emit(0u, hi);
}

static void imem_write_inst_pc(unsigned int pc, unsigned int lo, unsigned int hi)
{
    unsigned int page = (pc >> 8) & 3u;
    unsigned int off = (pc & 0xFFu) << 3;
    npu_wr(0x1818u, page);
    npu_wr(0x1000u + off, lo);
    npu_wr(0x1004u + off, hi);
}

static void code_upload_at(unsigned int base_pc)
{
    int i;
    unsigned int cur_page = 0xFFFFFFFFu;
    for(i = 0; i < code_len; i++) {
        unsigned int pc = base_pc + (unsigned int)i;
        unsigned int page = (pc >> 8) & 3u;
        unsigned int off = (pc & 0xFFu) << 3;
        if(page != cur_page) {
            npu_wr(0x1818u, page);
            cur_page = page;
        }
        npu_wr(0x1000u + off, code_lo[i]);
        npu_wr(0x1004u + off, code_hi[i]);
    }
    if(cur_page != 0u) {
        npu_wr(0x1818u, 0u);
    }
}

static void code_upload(void)
{
    int i;
    npu_wr(0x1818u, 0u);
    for(i = 0; i < code_len; i++) {
        npu_wr(0x1000u + (unsigned int)(i << 3), code_lo[i]);
        npu_wr(0x1004u + (unsigned int)(i << 3), code_hi[i]);
    }
}

static void imem_patch_regw_pc(unsigned int pc, unsigned int addr, unsigned int imm)
{
    unsigned int lo, hi;
    lo = ((imm & 0x03FFFFFFu) << 6);
    hi = ((3u & 0x1Fu) << 27) | ((addr & 0x3FFFFu) << 6) | ((imm >> 26) & 0x3Fu);
    imem_write_inst_pc(pc, lo, hi);
    npu_wr(0x1818u, 0u);
}

static void imem_patch_regw(int pc, unsigned addr, unsigned imm)
{
    unsigned int lo, hi;
    lo = ((imm & 0x03FFFFFFu) << 6);
    hi = ((3u & 0x1Fu) << 27) | ((addr & 0x3FFFFu) << 6) | ((imm >> 26) & 0x3Fu);
    npu_wr(0x1000u + (unsigned int)(pc << 3), lo);
    npu_wr(0x1004u + (unsigned int)(pc << 3), hi);
}

static unsigned int bias_csr_addr(int i)
{
    if(i < 4) return 0x2000Cu + (unsigned int)(i << 2);
    return 0x2004Cu + (unsigned int)((i - 4) << 2);
}

static void imem_patch_alu_i(int pc, unsigned op, unsigned rd, unsigned rs1, unsigned imm)
{
    unsigned int lo, hi;
    lo = (imm & 0x3FFFu) << 18;
    hi = ((imm >> 14) & 0x3FFFFu) | ((rs1 & 7u) << 21) | ((rd & 7u) << 24) | ((op & 0x1Fu) << 27);
    npu_wr(0x1000u + (unsigned int)(pc << 3), lo);
    npu_wr(0x1004u + (unsigned int)(pc << 3), hi);
}

static void micro_start(unsigned int pc)
{
    npu_wr(0x180Cu, pc);
    npu_wr(0x1800u, 1u);
}

static void micro_wait(void)
{
    while (npu_done_flag == 0u) { }
    npu_done_flag = 0u;
}

static void load_bytes_to_ub(const signed char *src, int nbytes, unsigned int ub_base)
{
    int off = 0;
    while(off < nbytes) {
        int chunk = nbytes - off;
        int i;
        unsigned int c1, c2, word;
        if(chunk > 4096) chunk = 4096;
        c1 = rdcycle();
        for(i = 0; i < chunk; i += 4) {
            word = ((const u32_alias *)(src + off))[i >> 2];
            npu_wr(0x000u + (unsigned int)i, word);
        }
        sched_m(1u, 0u, 0x22000u, ub_base + (unsigned int)off,
                (unsigned int)((chunk >> 4) - 1), 0u);
        sched_i(5u, 0u, 0x00000u, 0u, 0u);
        c2 = rdcycle(); tc_init_axi += (c2 - c1);
        c1 = rdcycle();
        sched_wait();
        sched_clear();
        c2 = rdcycle(); tc_init_wait += (c2 - c1);
        off += chunk;
    }
}

static void build_gemm_macro(int kin, int kb_n, int shift, int act)
{
    int jal_init, jal_reset, mt_loop, kb_loop;
    code_len = 0;
    g_init_pc = (unsigned int)code_len;
    emit_i(3u, 0u, 0x20008u, ((unsigned int)shift & 31u) | (((unsigned int)act & 1u) << 6), 0u);
    emit_alu_i(7u, 6u, 0u, 0x10000u);
    emit_alu_i(7u, 4u, 0u, 0x22000u);
    jal_init = emit_alu_i(24u, 0u, 0u, 0u);
    g_reset_pc = (unsigned int)code_len;
    emit_alu_i(7u, 4u, 0u, 0x22000u);
    jal_reset = emit_alu_i(24u, 0u, 0u, 0u);
    g_body_pc = (unsigned int)code_len;
    g_bias_pc[0] = (unsigned int)emit_i(3u, 0u, 0x2000Cu, 0u, 0u);
    g_bias_pc[1] = (unsigned int)emit_i(3u, 0u, 0x20010u, 0u, 0u);
    g_bias_pc[2] = (unsigned int)emit_i(3u, 0u, 0x20014u, 0u, 0u);
    g_bias_pc[3] = (unsigned int)emit_i(3u, 0u, 0x20018u, 0u, 0u);
    emit_alu_i(7u, 1u, 0u, 0u);
    emit_alu_i(7u, 3u, 0u, 3u);
    mt_loop = code_len;
    emit_alu_r(8u, 2u, 1u, 0u);
    emit_alu_r(8u, 7u, 6u, 0u);
    emit_alu_i(7u, 5u, 0u, (unsigned int)(kb_n - 1));
    kb_loop = code_len;
    emit_m(6u, 0u, 2u, 0x20040u, 63u, 1u);
    emit_m(2u, 0u, 7u, 0x20044u, 63u, 1u);
    emit_i(3u, 0u, 0x20000u, (8u << 1) | 1u, 0u);
    emit_i(4u, 0u, 0x00000u, 1u, 0u);
    emit_alu_i(7u, 2u, 2u, 64u);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_alu_i(7u, 5u, 5u, 0xFFFFFFFFu);
    emit_branch(19u, 5u, 0u, kb_loop - code_len);
    emit_m(6u, 0u, 2u, 0x20040u, 63u, 1u);
    emit_m(2u, 0u, 7u, 0x20044u, 63u, 1u);
    emit_i(3u, 0u, 0x20000u, (8u << 1) | 32u | 1u, 0u);
    emit_i(4u, 0u, 0x00000u, 1u, 0u);
    emit_m(2u, 2u, 0x20300u, 4u, 3u, 2u);
    emit_alu_i(7u, 4u, 4u, 16u);
    emit_alu_i(7u, 1u, 1u, (unsigned int)(4 * kin));
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, mt_loop - code_len);
    emit_alu_i(7u, 6u, 6u, (unsigned int)(kb_n * 256));
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
    patch_jal(jal_init, (int)g_body_pc - jal_init);
    patch_jal(jal_reset, (int)g_body_pc - jal_reset);
}

static void build_scores_macro(int h, int shift)
{
    int off = h * 64;
    int outer, inner;
    code_len = 0;
    emit_i(3u, 0u, 0x20008u, (unsigned int)shift, 0u);
    emit_i(3u, 0u, 0x2000Cu, 0u, 0u);
    emit_i(3u, 0u, 0x20010u, 0u, 0u);
    emit_i(3u, 0u, 0x20014u, 0u, 0u);
    emit_i(3u, 0u, 0x20018u, 0u, 0u);
    emit_alu_i(7u, 6u, 0u, 0x22000u + (unsigned int)off);
    emit_alu_i(7u, 1u, 0u, 0x22600u + (unsigned int)off);
    emit_alu_i(7u, 4u, 0u, 0x22C00u);
    emit_alu_i(7u, 5u, 0u, 3u);
    outer = code_len;
    emit_alu_r(8u, 2u, 6u, 0u);
    emit_alu_i(7u, 3u, 0u, 3u);
    inner = code_len;
    emit_m(6u, 0u, 2u, 0x20040u, 63u, 1u);
    emit_m(6u, 0u, 1u, 0x20044u, 63u, 1u);
    emit_i(3u, 0u, 0x20000u, (8u << 1) | 32u | 1u, 0u);
    emit_i(4u, 0u, 0x00000u, 1u, 0u);
    emit_m(2u, 2u, 0x20300u, 4u, 3u, 2u);
    emit_alu_i(7u, 2u, 2u, 512u);
    emit_alu_i(7u, 4u, 4u, 16u);
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, inner - code_len);
    emit_alu_i(7u, 1u, 1u, 512u);
    emit_alu_i(7u, 5u, 5u, 0xFFFFFFFFu);
    emit_branch(19u, 5u, 0u, outer - code_len);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
}

static void build_pv_macro(int shift)
{
    int outer, inner;
    code_len = 0;
    emit_i(3u, 0u, 0x20008u, (unsigned int)shift, 0u);
    emit_i(3u, 0u, 0x2000Cu, 0u, 0u);
    emit_i(3u, 0u, 0x20010u, 0u, 0u);
    emit_i(3u, 0u, 0x20014u, 0u, 0u);
    emit_i(3u, 0u, 0x20018u, 0u, 0u);
    emit_alu_i(7u, 7u, 0u, 0x22000u);
    emit_alu_i(7u, 2u, 0u, 0x22100u);
    emit_alu_i(7u, 4u, 0u, 0x22500u);
    emit_alu_i(7u, 5u, 0u, 16u);
    outer = code_len;
    emit_alu_r(8u, 1u, 7u, 0u);
    emit_alu_i(7u, 3u, 0u, 3u);
    inner = code_len;
    emit_m(6u, 0u, 1u, 0x20040u, 15u, 1u);
    emit_m(6u, 0u, 2u, 0x20044u, 15u, 1u);
    emit_i(3u, 0u, 0x20000u, (2u << 1) | 32u | 1u, 0u);
    emit_i(4u, 0u, 0x00000u, 1u, 0u);
    emit_m(2u, 2u, 0x20300u, 4u, 3u, 2u);
    emit_alu_i(7u, 1u, 1u, 64u);
    emit_alu_i(7u, 4u, 4u, 16u);
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, inner - code_len);
    emit_alu_i(7u, 2u, 2u, 64u);
    emit_alu_i(7u, 5u, 5u, 0xFFFFFFFFu);
    emit_branch(19u, 5u, 0u, outer - code_len);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
}


static void build_softmax_macro(unsigned int cfg)
{
    int loop;
    code_len = 0;
    emit_i(3u, 0u, 0x21500u, cfg, 0u);
    emit_alu_i(7u, 1u, 0u, 0x22000u);
    emit_alu_i(7u, 2u, 0u, 0x22100u);
    emit_alu_i(7u, 3u, 0u, 12u);
    loop = code_len;
    emit_m(1u, 0u, 1u, 0x21000u, 0u, 1u);
    emit_i(3u, 0u, 0x21510u, 8u, 0u);
    emit_i(4u, 0u, 0x00000u, 2u, 0u);
    emit_m(1u, 0u, 0x21480u, 2u, 0u, 2u);
    emit_alu_i(7u, 1u, 1u, 16u);
    emit_alu_i(7u, 2u, 2u, 16u);
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, loop - code_len);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
}

static void build_ln_macro(unsigned int cfg, unsigned int count)
{
    int loop;
    code_len = 0;
    emit_m(1u, 0u, 0x22000u, 0x21180u, 15u, 0u);
    emit_m(1u, 0u, 0x22100u, 0x21280u, 15u, 0u);
    emit_i(3u, 0u, 0x21500u, cfg, 0u);
    emit_alu_i(7u, 1u, 0u, 0x22200u);
    emit_alu_i(7u, 3u, 0u, count);
    loop = code_len;
    emit_alu_i(7u, 2u, 1u, 128u);
    emit_m(1u, 0u, 1u, 0x21000u, 7u, 1u);
    emit_m(1u, 0u, 2u, 0x21080u, 15u, 1u);
    emit_i(3u, 0u, 0x21510u, 7u, 0u);
    emit_i(4u, 0u, 0x00000u, 2u, 0u);
    emit_m(1u, 0u, 0x21380u, 1u, 15u, 2u);
    emit_alu_i(7u, 2u, 1u, 256u);
    emit_m(1u, 0u, 0x21480u, 2u, 7u, 2u);
    emit_alu_i(7u, 1u, 1u, 384u);
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, loop - code_len);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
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

// ---------------- generic linear GEMM (microcoded) ----------------
// qX: [S_TOK][kin] int8; W packed NPU words; bias int32 array [nout]
static void linear_gemm(const signed char *qX, int kin, int nout,
                        const unsigned int *wp, const int *bias,
                        int shift, int act, signed char *qY)
{
    int nt, g, gcount, gidx, mt, r, j;
    int kb_n = kin >> 6;
    int nt_n = nout >> 2;
    unsigned int c1, c2, word, pc;

    c1 = rdcycle();
    npu_wr(0x1808u, (unsigned int)kin);
    c2 = rdcycle(); tc_busw += (c2 - c1);

    load_weight_to_ub(wp, nt_n * kb_n * 64, 1);
    load_bytes_to_ub(qX, S_TOK * kin, 0u);

    c1 = rdcycle();
    build_gemm_macro(kin, kb_n, shift, act);
    code_upload();
    c2 = rdcycle(); tc_busw += (c2 - c1);

    g = 0;
    while(g < nt_n) {
        gcount = nt_n - g;
        if(gcount > 85) gcount = 85;
        for(gidx = 0; gidx < gcount; gidx++) {
            nt = g + gidx;
            c1 = rdcycle();
            imem_patch_regw((int)g_bias_pc[0], 0x2000Cu, (unsigned int)bias[nt*4 + 0]);
            imem_patch_regw((int)g_bias_pc[1], 0x20010u, (unsigned int)bias[nt*4 + 1]);
            imem_patch_regw((int)g_bias_pc[2], 0x20014u, (unsigned int)bias[nt*4 + 2]);
            imem_patch_regw((int)g_bias_pc[3], 0x20018u, (unsigned int)bias[nt*4 + 3]);
            if(nt == 0) pc = g_init_pc;
            else if(gidx == 0) pc = g_reset_pc;
            else pc = g_body_pc;
            micro_start(pc);
            c2 = rdcycle(); tc_busw += (c2 - c1);
            c1 = rdcycle();
            micro_wait();
            c2 = rdcycle(); tc_poll += (c2 - c1);
        }

        c1 = rdcycle();
        for(gidx = 0; gidx < gcount; gidx++) {
            for(mt = 0; mt < 3; mt++) {
                int tile = gidx * 3 + mt;
                for(r = 0; r < 4; r++) {
                    micro_words[tile*4 + r] = npu_rd(0x000u + (unsigned int)(tile*16 + r*4));
                }
            }
        }
        c2 = rdcycle(); tc_busr += (c2 - c1);

        c1 = rdcycle();
        for(gidx = 0; gidx < gcount; gidx++) {
            nt = g + gidx;
            for(mt = 0; mt < 3; mt++) {
                int tile = gidx * 3 + mt;
                for(r = 0; r < 4; r++) {
                    word = micro_words[tile*4 + r];
                    *(u32_alias *)(qY + (mt*4 + r)*nout + nt*4) = word;
                }
            }
        }
        c2 = rdcycle(); tc_quant += (c2 - c1);
        g += gcount;
    }
    prog_idx = 0u;
}

// ---------------- attention scores: Q_h * K_h^T (microcoded) ----------------
static void attn_scores_head(const signed char *qQ, const signed char *qK, int h,
                             int shift, signed char *qS)
{
    int nt, mt, r, j, w;
    unsigned int c1, c2, word;
    const int off = h * 64;

    c1 = rdcycle();
    npu_wr(0x1808u, (unsigned int)HIDDEN);
    c2 = rdcycle(); tc_busw += (c2 - c1);

    // Stage raw qQ at mailbox 0x000 and qK at 0x600 (both 12x128 int8).
    c1 = rdcycle();
    for (r = 0; r < S_TOK; r++) {
        for (w = 0; w < 32; w++) {
            word = ((const u32_alias *)(qQ + r*HIDDEN))[w];
            npu_wr(0x000u + (unsigned int)(r*HIDDEN + 4*w), word);
            word = ((const u32_alias *)(qK + r*HIDDEN))[w];
            npu_wr(0x600u + (unsigned int)(r*HIDDEN + 4*w), word);
        }
    }
    c2 = rdcycle(); tc_pack += (c2 - c1);

    c1 = rdcycle();
    build_scores_macro(h, shift);
    code_upload();
    micro_start(0u);
    c2 = rdcycle(); tc_busw += (c2 - c1);
    c1 = rdcycle();
    micro_wait();
    c2 = rdcycle(); tc_poll += (c2 - c1);

    c1 = rdcycle();
    for(nt = 0; nt < 3; nt++) {
        for(mt = 0; mt < 3; mt++) {
            int tile = nt * 3 + mt;
            for(r = 0; r < 4; r++) {
                micro_words[tile*4 + r] = npu_rd(0xC00u + (unsigned int)(tile*16 + r*4));
            }
        }
    }
    c2 = rdcycle(); tc_busr += (c2 - c1);

    c1 = rdcycle();
    for(nt = 0; nt < 3; nt++) {
        for(mt = 0; mt < 3; mt++) {
            int tile = nt * 3 + mt;
            for(r = 0; r < 4; r++) {
                word = micro_words[tile*4 + r];
                *(u32_alias *)(qS + (mt*4 + r)*S_TOK + nt*4) = word;
            }
        }
    }
    c2 = rdcycle(); tc_quant += (c2 - c1);
    prog_idx = 0u;
}

// ---------------- softmax rows (scores -> probs, scale 1/128, microcoded) ----------------
static void attn_softmax(signed char *qS, int e_dot, signed char *qP)
{
    int i, w;
    unsigned int word;
    int shift = 7 + e_dot;
    unsigned int cfg = ((unsigned int)S_TOK << 8) | ((unsigned int)shift & 15u);

    // Stage all 12 score rows (16 bytes each, padded) into mailbox 0x000.
    for (i = 0; i < S_TOK; i++) {
        for (w = 0; w < 4; w++) {
            word = 0u;
            if (w < 3) {
                word = ((const u32_alias *)(qS + i*S_TOK))[w];
            }
            npu_wr(0x000u + (unsigned int)(i*16 + w*4), word);
        }
    }

    build_softmax_macro(cfg);
    code_upload();
    micro_start(0u);
    micro_wait();

    // Output rows are in mailbox 0x100, 16 bytes per row.
    for (i = 0; i < S_TOK; i++) {
        for (w = 0; w < 3; w++) {
            word = npu_rd(0x100u + (unsigned int)(i*16 + w*4));
            ((u32_alias *)(qP + i*S_TOK))[w] = word;
        }
    }
    prog_idx = 0u;
}

// ---------------- PV: P * V_h (microcoded) ----------------
static void attn_pv_head(const signed char *qP, const signed char *qV, int h,
                         int shift, signed char *qCtx)
{
    int nt, mt, r, c, w, j;
    unsigned int c1, c2, word;
    unsigned char bv;
    const int off = h * 64;

    c1 = rdcycle();
    npu_wr(0x1808u, 16u);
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

    c1 = rdcycle();
    build_pv_macro(shift);
    code_upload();
    micro_start(0u);
    c2 = rdcycle(); tc_busw += (c2 - c1);
    c1 = rdcycle();
    micro_wait();
    c2 = rdcycle(); tc_poll += (c2 - c1);

    c1 = rdcycle();
    for(nt = 0; nt < 16; nt++) {
        for(mt = 0; mt < 3; mt++) {
            int tile = nt * 3 + mt;
            for(r = 0; r < 4; r++) {
                micro_words[tile*4 + r] = npu_rd(0x500u + (unsigned int)(tile*16 + r*4));
            }
        }
    }
    c2 = rdcycle(); tc_busr += (c2 - c1);

    c1 = rdcycle();
    for(nt = 0; nt < 16; nt++) {
        for(mt = 0; mt < 3; mt++) {
            int tile = nt * 3 + mt;
            for(r = 0; r < 4; r++) {
                word = micro_words[tile*4 + r];
                *(u32_alias *)(qCtx + (mt*4 + r)*HIDDEN + off + nt*4) = word;
            }
        }
    }
    c2 = rdcycle(); tc_quant += (c2 - c1);
    prog_idx = 0u;
}

// Convert float to signed 16-bit Q10.
static short f2q10(float v)
{
    int x = (int)roundf(v * 1024.0f);
    if (x > 32767) x = 32767;
    if (x < -32768) x = -32768;
    return (short)x;
}

// ---------------- hardware vector: residual + LayerNorm + quantize (microcoded) ----------------
static void residual_ln_quant(const signed char *qIn, int e_in,
                              const short *hRes, const float *gamma, const float *beta,
                              int e_out, short *hOut, signed char *qOut)
{
    int w, i, g, gcount, gidx;
    unsigned int word;
    int a_in = 10 + e_in;
    int b_in = 10 + e_out;
    unsigned int cfg = (unsigned int)(((b_in & 15) << 4) | (a_in & 15));
    short g0, g1, b0, b1;

    // Write gamma/beta (Q10) into mailbox 0x000 / 0x100.
    for (w = 0; w < 64; w = w + 1) {
        g0 = f2q10(gamma[2*w]);
        g1 = f2q10(gamma[2*w + 1]);
        word = (unsigned int)(unsigned short)g0
             | ((unsigned int)(unsigned short)g1 << 16);
        npu_wr(0x000u + (unsigned int)(w << 2), word);
        b0 = f2q10(beta[2*w]);
        b1 = f2q10(beta[2*w + 1]);
        word = (unsigned int)(unsigned short)b0
             | ((unsigned int)(unsigned short)b1 << 16);
        npu_wr(0x100u + (unsigned int)(w << 2), word);
    }

    // Process tokens in groups of 9; each token uses 384 bytes in-place
    // at mailbox 0x200 + idx*384 (qIn@+0, hRes@+128 -> hOut@+0, qOut@+256).
    g = 0;
    while(g < S_TOK) {
        gcount = S_TOK - g;
        if(gcount > 9) gcount = 9;

        for(gidx = 0; gidx < gcount; gidx++) {
            unsigned int base = 0x200u + (unsigned int)(gidx * 384);
            int tok = g + gidx;
            for (w = 0; w < 32; w = w + 1) {
                word = ((const u32_alias *)(qIn + tok*HIDDEN))[w];
                npu_wr(base + (unsigned int)(w << 2), word);
            }
            for (w = 0; w < 64; w = w + 1) {
                word = ((const u32_alias *)(hRes + tok*HIDDEN))[w];
                npu_wr(base + 128u + (unsigned int)(w << 2), word);
            }
        }

        build_ln_macro(cfg, (unsigned int)gcount);
        code_upload();
        micro_start(0u);
        micro_wait();

        for(gidx = 0; gidx < gcount; gidx++) {
            unsigned int base = 0x200u + (unsigned int)(gidx * 384);
            int tok = g + gidx;
            for (w = 0; w < 64; w = w + 1) {
                word = npu_rd(base + (unsigned int)(w << 2));
                ((u32_alias *)(hOut + tok*HIDDEN))[w] = word;
            }
            for (w = 0; w < 32; w = w + 1) {
                word = npu_rd(base + 256u + (unsigned int)(w << 2));
                ((u32_alias *)(qOut + tok*HIDDEN))[w] = word;
            }
        }
        g += gcount;
    }
    prog_idx = 0u;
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
    int i, nt, kb, s, j;
    int v;
    int acc;
    int shift_h = 10 + E_HEAD_H;
    unsigned int word;
    unsigned int bbase;
    signed char hq[HIDDEN];
    signed char pooled[HIDDEN];

    for (i = 0; i < HIDDEN; i++) {
        v = (int)hClsQ10[i];
        v = (v + (1 << (shift_h - 1))) >> shift_h;
        if (v > 127) v = 127;
        if (v < -127) v = -127;
        hq[i] = (signed char)v;
    }

    load_lut(TANH_LUT);

    // Stage hq as row0 of A low bank; A high bank rows4..7 are zero.
    for (i = 0; i < HIDDEN; i++) {
        word = (unsigned int)(unsigned char)hq[i];
        npu_wr(0x000u + (unsigned int)(i << 2), word);
        npu_wr(0x600u + (unsigned int)(i << 2), 0u);
    }

    for (nt = 0; nt < (HIDDEN >> 4); nt++) {
        code_len = 0;
        emit_i(3u, 0u, 0x20008u,
               ((unsigned int)SH_HEAD_POOLER & 31u) | 64u, 0u);
        for (i = 0; i < 16; i++) {
            emit_i(3u, 0u, bias_csr_addr(i),
                   (unsigned int)B_HEAD_POOL[nt*16 + i], 0u);
        }
        bbase = 0x10000u + (unsigned int)(nt * 2048);
        for (kb = 0; kb < 2; kb++) {
            emit_m(2u, 0u, 0x22000u + (unsigned int)(kb * 256), 0x20040u, 63u, 0u);
            emit_m(2u, 0u, 0x22600u + (unsigned int)(kb * 256), 0x20080u, 63u, 0u);
            emit_m(2u, 0u, bbase + (unsigned int)(kb*1024 + 0), 0x20044u, 63u, 0u);
            emit_m(2u, 0u, bbase + (unsigned int)(kb*1024 + 256), 0x20084u, 63u, 0u);
            emit_m(2u, 0u, bbase + (unsigned int)(kb*1024 + 512), 0x20088u, 63u, 0u);
            emit_m(2u, 0u, bbase + (unsigned int)(kb*1024 + 768), 0x2008Cu, 63u, 0u);
            emit_i(3u, 0u, 0x20000u, (8u << 1) | ((kb == 1) ? 32u : 0u) | 1u, 0u);
            emit_i(4u, 0u, 0x00000u, 1u, 0u);
        }
        for (s = 0; s < 4; s++) {
            emit_m(2u, 2u, 0x20300u + (unsigned int)(s * 16),
                   0x22200u + (unsigned int)(s * 16), 3u, 0u);
        }
        emit_i(5u, 0u, 0x00000u, 0u, 0u);
        code_upload();
        micro_start(0u);
        micro_wait();
        prog_idx = 0u;

        for (s = 0; s < 4; s++) {
            word = npu_rd(0x200u + (unsigned int)(s << 4));
            for (j = 0; j < 4; j++) {
                pooled[nt*16 + s*4 + j] = (signed char)((word >> (8*j)) & 0xFFu);
            }
        }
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

// ---------------- UB-resident (512KB) microcoded kernels ----------------
#define UB_QHIDDEN  0x00000u
#define UB_QQ       0x01000u
#define UB_QK       0x02000u
#define UB_QV       0x03000u
#define UB_QS       0x04000u
#define UB_QP       0x04100u
#define UB_QCTX     0x04200u
#define UB_QAO      0x04A00u
#define UB_QLN1     0x05200u
#define UB_QG       0x05A00u
#define UB_QOUT2    0x07A00u
#define UB_HQ10     0x08200u
#define UB_HATTNQ10 0x08E00u
#define UB_G_L0_LN1 0x09A00u
#define UB_B_L0_LN1 0x09B00u
#define UB_G_L0_LN2 0x09C00u
#define UB_B_L0_LN2 0x09D00u
#define UB_G_L1_LN1 0x09E00u
#define UB_B_L1_LN1 0x09F00u
#define UB_G_L1_LN2 0x0A000u
#define UB_B_L1_LN2 0x0A100u

#define UB_W_L0_Q  0x40000u
#define UB_W_L0_K  0x44000u
#define UB_W_L0_V  0x48000u
#define UB_W_L0_O  0x4C000u
#define UB_W_L0_W1 0x50000u
#define UB_W_L0_W2 0x60000u
#define UB_W_L1_Q  0x70000u
#define UB_W_L1_K  0x74000u
#define UB_W_L1_V  0x78000u
#define UB_W_L1_O  0x7C000u
#define UB_W_L1_W1 0x80000u
#define UB_W_L1_W2 0x90000u

static void clear_ub_low(unsigned int ub_addr, int nbytes)
{
    int off = 0;
    while(off < nbytes) {
        int chunk = nbytes - off;
        int i;
        unsigned int c1, c2;
        if(chunk > 4096) chunk = 4096;
        c1 = rdcycle();
        for(i = 0; i < chunk; i += 4) {
            npu_wr(0x000u + (unsigned int)i, 0u);
        }
        sched_m(1u, 0u, 0x22000u, ub_addr + (unsigned int)off,
                (unsigned int)((chunk >> 4) - 1), 0u);
        sched_i(5u, 0u, 0x00000u, 0u, 0u);
        c2 = rdcycle(); tc_init_axi += (c2 - c1);
        c1 = rdcycle();
        sched_wait();
        sched_clear();
        c2 = rdcycle(); tc_init_wait += (c2 - c1);
        off += chunk;
    }
}

static void load_words_high(const unsigned int *wp, int nwords, unsigned int dst)
{
    int done = 0;
    while(done < nwords) {
        int cw = nwords - done;
        int i;
        unsigned int c1, c2;
        if(cw > 1024) cw = 1024;
        c1 = rdcycle();
        for(i = 0; i < cw; i++) {
            npu_wr(0x000u + (unsigned int)(i << 2), wp[done + i]);
        }
        code_len = 0;
        emit_alu_i(7u, 1u, 0u, dst + (unsigned int)(done << 2));
        emit_m(1u, 0u, 0x22000u, 1u, (unsigned int)((cw >> 2) - 1), 2u);
        emit_i(5u, 0u, 0x00000u, 0u, 0u);
        code_upload();
        micro_start(0u);
        c2 = rdcycle(); tc_axi_w_weight += (c2 - c1);
        c1 = rdcycle();
        micro_wait();
        c2 = rdcycle(); tc_wait_weight += (c2 - c1);
        done += cw;
    }
}

static inline void dma_cache_clean(const void *p, unsigned int bytes)
{
    // On Zynq-7000 PS7: replace with Xil_DCacheFlushRange((UINTPTR)p, bytes)
    // so ARM dirty D-cache lines reach DDR before HP master_dma reads them.
    // Simulated picorv32 target has no data cache.
    (void)p;
    (void)bytes;
    __asm__ volatile("" ::: "memory");
}

static void dma_add_weight_transfer(unsigned int src_ddr, unsigned int dst_ub_logical, unsigned int len_bytes)
{
    dma_cache_clean((const void *)src_ddr, len_bytes);
    emit_i(3u, 0u, 0x23008u, src_ddr, 0u);          // SRC_ADDR
    emit_i(3u, 0u, 0x2300Cu, dst_ub_logical, 0u);    // DST_ADDR (UB logical)
    emit_i(3u, 0u, 0x23010u, len_bytes, 0u);         // LEN bytes
    emit_i(3u, 0u, 0x23014u, 0u, 0u);                // MODE = DDR -> UB
    emit_i(3u, 0u, 0x23000u, 1u, 0u);                // CTRL START
    emit_i(4u, 0u, 0x00000u, 4u, 0u);                // WAIT_EVT dma_irq (evt bit2)
}

static void load_weights_dma(void)
{
    unsigned int c1, c2;
    c1 = rdcycle();
    code_len = 0;
    dma_add_weight_transfer((unsigned int)W_L0_Q, UB_W_L0_Q - 0x20000u, 16384u);
    dma_add_weight_transfer((unsigned int)W_L0_K, UB_W_L0_K - 0x20000u, 16384u);
    dma_add_weight_transfer((unsigned int)W_L0_V, UB_W_L0_V - 0x20000u, 16384u);
    dma_add_weight_transfer((unsigned int)W_L0_WO, UB_W_L0_O - 0x20000u, 16384u);
    dma_add_weight_transfer((unsigned int)W_L0_W1, UB_W_L0_W1 - 0x20000u, 65536u);
    dma_add_weight_transfer((unsigned int)W_L0_W2, UB_W_L0_W2 - 0x20000u, 65536u);
    dma_add_weight_transfer((unsigned int)W_L1_Q, UB_W_L1_Q - 0x20000u, 16384u);
    dma_add_weight_transfer((unsigned int)W_L1_K, UB_W_L1_K - 0x20000u, 16384u);
    dma_add_weight_transfer((unsigned int)W_L1_V, UB_W_L1_V - 0x20000u, 16384u);
    dma_add_weight_transfer((unsigned int)W_L1_WO, UB_W_L1_O - 0x20000u, 16384u);
    dma_add_weight_transfer((unsigned int)W_L1_W1, UB_W_L1_W1 - 0x20000u, 65536u);
    dma_add_weight_transfer((unsigned int)W_L1_W2, UB_W_L1_W2 - 0x20000u, 65536u);
    dma_add_weight_transfer((unsigned int)W_HEAD_POOL, 0x10000u, 16384u);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
    code_upload();
    micro_start(0u);
    c2 = rdcycle(); tc_axi_w_weight += (c2 - c1);
    c1 = rdcycle();
    micro_wait();
    c2 = rdcycle(); tc_wait_weight += (c2 - c1);
    prog_idx = 0u;
}

static void read_ub_low_to_words(unsigned int ub_addr, int nbytes, unsigned int *dst)
{
    int w;
    unsigned int c1, c2;
    prog_idx = 0u;
    c1 = rdcycle();
    sched_m(1u, 0u, ub_addr, 0x22000u, (unsigned int)((nbytes >> 4) - 1), 0u);
    sched_i(5u, 0u, 0x00000u, 0u, 0u);
    c2 = rdcycle(); tc_busw += (c2 - c1);
    c1 = rdcycle();
    sched_wait();
    sched_clear();
    c2 = rdcycle(); tc_poll += (c2 - c1);
    c1 = rdcycle();
    for(w = 0; w < (nbytes >> 2); w++) {
        dst[w] = npu_rd(0x000u + (unsigned int)(w << 2));
    }
    c2 = rdcycle(); tc_busr += (c2 - c1);
}

static void upload_q10_param(const float *src, unsigned int ub_addr)
{
    static short tmp[128] __attribute__((aligned(4)));
    int i;
    for(i = 0; i < 128; i++) {
        tmp[i] = f2q10(src[i]);
    }
    load_bytes_to_ub((const signed char *)tmp, 256, ub_addr);
}

static void emit_bias_zero_all(void)
{
    int i;
    for(i = 0; i < 16; i++) {
        emit_i(3u, 0u, bias_csr_addr(i), 0u, 0u);
    }
}

static void build_gemm_macro_ub(int kin, int kb_n, int nout, int shift, int act,
                                unsigned int x_ub, unsigned int y_ub, int transposed)
{
    int jal_init, mt_loop, kb_loop, i, s;
    unsigned int mt_n = (unsigned int)((S_TOK + 7) / 8);
    unsigned int out_mode = transposed ? 6u : 3u;
    unsigned int delta, end_adj;
    code_len = 0;
    g_init_pc = 0u;
    emit_i(3u, 0u, 0x20008u, ((unsigned int)shift & 31u) | (((unsigned int)act & 1u) << 6), 0u);
    emit_alu_i(7u, 4u, 0u, y_ub);
    jal_init = emit_alu_i(24u, 0u, 0u, 0u);
    g_body_pc = (unsigned int)code_len;
    for(i = 0; i < 16; i++) {
        g_bias_pc[i] = (unsigned int)emit_i(3u, 0u, bias_csr_addr(i), 0u, 0u);
    }
    emit_alu_i(7u, 1u, 0u, x_ub);
    emit_alu_i(7u, 3u, 0u, mt_n);
    mt_loop = code_len;
    emit_alu_r(8u, 2u, 1u, 0u);
    emit_alu_i(7u, 6u, 1u, (unsigned int)(4 * kin));
    g_bbase_pc = (unsigned int)emit_alu_i(7u, 7u, 0u, 0u);
    emit_alu_i(7u, 5u, 0u, (unsigned int)(kb_n - 1));
    kb_loop = code_len;
    emit_m(6u, 0u, 2u, 0x20040u, 63u, 1u);
    emit_m(6u, 0u, 6u, 0x20080u, 63u, 1u);
    emit_m(2u, 0u, 7u, 0x20044u, 63u, 1u);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_m(2u, 0u, 7u, 0x20084u, 63u, 1u);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_m(2u, 0u, 7u, 0x20088u, 63u, 1u);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_m(2u, 0u, 7u, 0x2008Cu, 63u, 1u);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_i(3u, 0u, 0x20000u, (8u << 1) | 1u, 0u);
    emit_i(4u, 0u, 0x00000u, 1u, 0u);
    emit_alu_i(7u, 2u, 2u, 64u);
    emit_alu_i(7u, 6u, 6u, 64u);
    emit_alu_i(7u, 5u, 5u, 0xFFFFFFFFu);
    emit_branch(19u, 5u, 0u, kb_loop - code_len);
    emit_m(6u, 0u, 2u, 0x20040u, 63u, 1u);
    emit_m(6u, 0u, 6u, 0x20080u, 63u, 1u);
    emit_m(2u, 0u, 7u, 0x20044u, 63u, 1u);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_m(2u, 0u, 7u, 0x20084u, 63u, 1u);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_m(2u, 0u, 7u, 0x20088u, 63u, 1u);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_m(2u, 0u, 7u, 0x2008Cu, 63u, 1u);
    emit_i(3u, 0u, 0x20000u, (8u << 1) | 32u | 1u, 0u);
    emit_i(4u, 0u, 0x00000u, 1u, 0u);
    for(s = 0; s < 8; s++) {
        emit_m(2u, out_mode, 0x20300u + (unsigned int)(s * 16), 4u, 3u, 2u);
        if(transposed) {
            if((s == 3) || (s == 7)) delta = (unsigned int)-188;
            else delta = 64u;
        }
        else {
            if((s == 3) || (s == 7)) delta = 4u * (unsigned int)nout - 12u;
            else delta = 4u;
        }
        emit_alu_i(7u, 4u, 4u, delta);
    }
    emit_alu_i(7u, 1u, 1u, (unsigned int)(8 * kin));
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, mt_loop - code_len);
    if(transposed) end_adj = 256u - 8u * mt_n;
    else end_adj = 16u - 8u * mt_n * (unsigned int)nout;
    emit_alu_i(7u, 4u, 4u, end_adj);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
    patch_jal(jal_init, (int)g_body_pc - jal_init);
}

static void linear_gemm_ub(int kin, int nout, unsigned int w_ub, const int *bias,
                           int shift, int act, unsigned int x_ub,
                           unsigned int y_ub, int transposed)
{
    int nt, i, nt_n = nout >> 4;
    int kb_n = kin >> 6;
    unsigned int c1, c2, bbase, base;

    c1 = rdcycle();
    npu_wr(0x1808u, (unsigned int)kin);
    npu_wr(0x1810u, transposed ? 16u : (unsigned int)nout);
    build_gemm_macro_ub(kin, kb_n, nout, shift, act, x_ub, y_ub, transposed);
    // Two code slots in page 0 (PC 0 and PC 128) so the host can patch
    // the next tile while the NPU executes the current tile.
    if(code_len <= 128) {
        code_upload_at(0u);
        code_upload_at(128u);
    }
    else {
        code_upload();
    }
    c2 = rdcycle(); tc_axi_w_cfg += (c2 - c1);

    if(code_len > 128) {
        for(nt = 0; nt < nt_n; nt++) {
            c1 = rdcycle();
            for(i = 0; i < 16; i++) {
                imem_patch_regw((int)g_bias_pc[i], bias_csr_addr(i),
                                (unsigned int)bias[nt*16 + i]);
            }
            bbase = w_ub + (unsigned int)(nt * kb_n * 1024);
            imem_patch_alu_i((int)g_bbase_pc, 7u, 7u, 0u, bbase);
            micro_start(nt == 0 ? g_init_pc : g_body_pc);
            c2 = rdcycle(); tc_axi_w_cfg += (c2 - c1);
            c1 = rdcycle();
            micro_wait();
            c2 = rdcycle(); tc_gemm_wait += (c2 - c1);
        }
    }
    else {
        for(nt = 0; nt < nt_n; nt++) {
            base = (nt & 1) ? 128u : 0u;
            c1 = rdcycle();
            for(i = 0; i < 16; i++) {
                imem_patch_regw((int)(base + g_bias_pc[i]), bias_csr_addr(i),
                                (unsigned int)bias[nt*16 + i]);
            }
            bbase = w_ub + (unsigned int)(nt * kb_n * 1024);
            imem_patch_alu_i((int)(base + g_bbase_pc), 7u, 7u, 0u, bbase);
            c2 = rdcycle(); tc_axi_w_cfg += (c2 - c1);
            if(nt == 0) {
                micro_start(base + g_init_pc);
            }
            else {
                c1 = rdcycle();
                micro_wait();
                c2 = rdcycle(); tc_gemm_wait += (c2 - c1);
                micro_start(base + g_body_pc);
            }
        }
        c1 = rdcycle();
        micro_wait();
        c2 = rdcycle(); tc_gemm_wait += (c2 - c1);
    }
    prog_idx = 0u;
}

static void build_scores_macro_ub(int h, int shift, unsigned int qQ_ub,
                                  unsigned int qK_ub, unsigned int qS_ub)
{
    int off = h * 64;
    int outer, inner, s;
    unsigned int mt_n = (unsigned int)((S_TOK + 7) / 8);
    unsigned int nt_n = (unsigned int)((S_TOK + 15) / 16);
    unsigned int delta;
    code_len = 0;
    emit_i(3u, 0u, 0x20008u, (unsigned int)shift, 0u);
    emit_bias_zero_all();
    emit_alu_i(7u, 7u, 0u, qK_ub + (unsigned int)off);
    emit_alu_i(7u, 5u, 0u, nt_n);
    emit_alu_i(7u, 4u, 0u, qS_ub);
    outer = code_len;
    emit_alu_i(7u, 1u, 0u, qQ_ub + (unsigned int)off);
    emit_alu_i(7u, 3u, 0u, mt_n);
    inner = code_len;
    emit_alu_i(7u, 6u, 1u, (unsigned int)(4 * HIDDEN));
    emit_alu_r(8u, 2u, 7u, 0u);
    emit_m(6u, 0u, 1u, 0x20040u, 63u, 1u);
    emit_m(6u, 0u, 6u, 0x20080u, 63u, 1u);
    emit_m(6u, 0u, 2u, 0x20044u, 63u, 1u);
    emit_alu_i(7u, 2u, 2u, (unsigned int)(4 * HIDDEN));
    emit_m(6u, 0u, 2u, 0x20084u, 63u, 1u);
    emit_alu_i(7u, 2u, 2u, (unsigned int)(4 * HIDDEN));
    emit_m(6u, 0u, 2u, 0x20088u, 63u, 1u);
    emit_alu_i(7u, 2u, 2u, (unsigned int)(4 * HIDDEN));
    emit_m(6u, 0u, 2u, 0x2008Cu, 63u, 1u);
    emit_i(3u, 0u, 0x20000u, (8u << 1) | 32u | 1u, 0u);
    emit_i(4u, 0u, 0x00000u, 1u, 0u);
    for(s = 0; s < 8; s++) {
        emit_m(2u, 3u, 0x20300u + (unsigned int)(s * 16), 4u, 3u, 2u);
        if((s == 3) || (s == 7)) delta = 52u;
        else delta = 4u;
        emit_alu_i(7u, 4u, 4u, delta);
    }
    emit_alu_i(7u, 1u, 1u, (unsigned int)(8 * HIDDEN));
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, inner - code_len);
    emit_alu_i(7u, 4u, 4u, 16u - 8u * mt_n * 16u);
    emit_alu_i(7u, 7u, 7u, (unsigned int)(16 * HIDDEN));
    emit_alu_i(7u, 5u, 5u, 0xFFFFFFFFu);
    emit_branch(19u, 5u, 0u, outer - code_len);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
}

static void attn_scores_ub(int h, int shift, unsigned int qQ_ub,
                           unsigned int qK_ub, unsigned int qS_ub)
{
    unsigned int c1, c2;
    c1 = rdcycle();
    npu_wr(0x1808u, (unsigned int)HIDDEN);
    npu_wr(0x1810u, 16u);
    build_scores_macro_ub(h, shift, qQ_ub, qK_ub, qS_ub);
    code_upload();
    micro_start(0u);
    c2 = rdcycle(); tc_axi_w_cfg += (c2 - c1);
    c1 = rdcycle();
    micro_wait();
    c2 = rdcycle(); tc_attn_wait += (c2 - c1);
    prog_idx = 0u;
}

static void build_pv_macro_ub(int h, int shift, unsigned int qP_ub,
                              unsigned int qVt_ub, unsigned int qCtx_ub)
{
    int outer, inner, s;
    unsigned int mt_n = (unsigned int)((S_TOK + 7) / 8);
    unsigned int delta;
    code_len = 0;
    emit_i(3u, 0u, 0x20008u, (unsigned int)shift, 0u);
    emit_bias_zero_all();
    emit_alu_i(7u, 7u, 0u, qVt_ub + (unsigned int)(h * 1024));
    emit_alu_i(7u, 4u, 0u, qCtx_ub + (unsigned int)(h * 64));
    emit_alu_i(7u, 5u, 0u, 4u);
    outer = code_len;
    emit_alu_i(7u, 1u, 0u, qP_ub);
    emit_alu_i(7u, 3u, 0u, mt_n);
    inner = code_len;
    emit_alu_i(7u, 6u, 1u, 64u);
    emit_alu_r(8u, 2u, 7u, 0u);
    emit_m(6u, 0u, 1u, 0x20040u, 15u, 1u);
    emit_m(6u, 0u, 6u, 0x20080u, 15u, 1u);
    emit_m(6u, 0u, 2u, 0x20044u, 15u, 1u);
    emit_alu_i(7u, 2u, 2u, 64u);
    emit_m(6u, 0u, 2u, 0x20084u, 15u, 1u);
    emit_alu_i(7u, 2u, 2u, 64u);
    emit_m(6u, 0u, 2u, 0x20088u, 15u, 1u);
    emit_alu_i(7u, 2u, 2u, 64u);
    emit_m(6u, 0u, 2u, 0x2008Cu, 15u, 1u);
    emit_i(3u, 0u, 0x20000u, (2u << 1) | 32u | 1u, 0u);
    emit_i(4u, 0u, 0x00000u, 1u, 0u);
    for(s = 0; s < 8; s++) {
        emit_m(2u, 3u, 0x20300u + (unsigned int)(s * 16), 4u, 3u, 2u);
        if((s == 3) || (s == 7)) delta = 4u * (unsigned int)HIDDEN - 12u;
        else delta = 4u;
        emit_alu_i(7u, 4u, 4u, delta);
    }
    emit_alu_i(7u, 1u, 1u, 128u);
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, inner - code_len);
    emit_alu_i(7u, 4u, 4u, 16u - 8u * mt_n * (unsigned int)HIDDEN);
    emit_alu_i(7u, 7u, 7u, 256u);
    emit_alu_i(7u, 5u, 5u, 0xFFFFFFFFu);
    emit_branch(19u, 5u, 0u, outer - code_len);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
}

static void attn_pv_ub(int h, int shift, unsigned int qP_ub,
                       unsigned int qVt_ub, unsigned int qCtx_ub)
{
    unsigned int c1, c2;
    c1 = rdcycle();
    npu_wr(0x1808u, 16u);
    npu_wr(0x1810u, (unsigned int)HIDDEN);
    build_pv_macro_ub(h, shift, qP_ub, qVt_ub, qCtx_ub);
    code_upload();
    micro_start(0u);
    c2 = rdcycle(); tc_axi_w_cfg += (c2 - c1);
    c1 = rdcycle();
    micro_wait();
    c2 = rdcycle(); tc_pv_wait += (c2 - c1);
    prog_idx = 0u;
}

static void build_softmax_macro_ub(unsigned int cfg, unsigned int qS_ub, unsigned int qP_ub)
{
    int loop;
    code_len = 0;
    emit_i(3u, 0u, 0x21500u, cfg, 0u);
    emit_alu_i(7u, 1u, 0u, qS_ub);
    emit_alu_i(7u, 2u, 0u, qP_ub);
    emit_alu_i(7u, 3u, 0u, 12u);
    loop = code_len;
    emit_m(1u, 0u, 1u, 0x21000u, 0u, 1u);
    emit_i(3u, 0u, 0x21510u, 8u, 0u);
    emit_i(4u, 0u, 0x00000u, 2u, 0u);
    emit_m(1u, 0u, 0x21480u, 2u, 0u, 2u);
    emit_alu_i(7u, 1u, 1u, 16u);
    emit_alu_i(7u, 2u, 2u, 16u);
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    emit_branch(19u, 3u, 0u, loop - code_len);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
}

static unsigned int g_softmax_cfg_off;
static unsigned int g_softmax_cfg_pc;

static void build_task_dispatcher(int n_tasks)
{
    int loop_pc, may_fill, try_s2, try_s3, do_start, skip_fill;
    int pick_pc, pick_loop, pick_found, do_disp, all_done;
    int b_blt_fill, b_jal_skipfill, b_beq_s2, b_jal_start1, b_beq_s3, b_jal_start2;
    int b_beq_sk3, b_jal_startloop, b_bne_pick, b_blt_loop, b_beq_done, b_jal_loop2;
    int b_jal_noready, b_bne_found, b_bne_nowrap1, b_bne_pickloop, b_bne_nowrap2;
    int j_after_disp;

    code_len = 0;
    g_softmax_cfg_off = (unsigned int)code_len;
    emit_i(3u, 0u, 0x21500u, 0u, 0u);           // VEC softmax cfg (host patched)
    emit_alu_i(7u, 1u, 0u, 0x20u);              // token bit mask (EVT bit5)
    emit_csr(2u, 0u, 1u, 0x814u);               // CSRRS x0, EVT, r1: set token
    emit_alu_i(7u, 4u, 0u, 0u);                 // r4 = next task id
    emit_alu_i(7u, 5u, 0u, 1u);                 // r5 = round-robin next slot

    loop_pc = code_len;
    emit_csr(2u, 7u, 0u, 0x820u);               // CSRRS r7, TASK_STATUS, x0
    emit_alu_i(7u, 2u, 0u, (unsigned int)n_tasks);
    b_blt_fill = code_emit(0u, 0u);             // BLT r4,r2,may_fill
    b_jal_skipfill = code_emit(0u, 0u);         // JAL skip_fill

    may_fill = code_len;
    emit_alu_i(7u, 1u, 0u, 0x20u);
    emit_alu_r(10u, 1u, 7u, 1u);                // AND r1 = free slot1 bit
    b_beq_s2 = code_emit(0u, 0u);               // BEQ r1,x0,try_s2
    emit_alu_i(7u, 1u, 0u, 1u);
    b_jal_start1 = code_emit(0u, 0u);           // JAL do_start

    try_s2 = code_len;
    emit_alu_i(7u, 1u, 0u, 0x40u);
    emit_alu_r(10u, 1u, 7u, 1u);
    b_beq_s3 = code_emit(0u, 0u);               // BEQ r1,x0,try_s3
    emit_alu_i(7u, 1u, 0u, 2u);
    b_jal_start2 = code_emit(0u, 0u);           // JAL do_start

    try_s3 = code_len;
    emit_alu_i(7u, 1u, 0u, 0x80u);
    emit_alu_r(10u, 1u, 7u, 1u);
    b_beq_sk3 = code_emit(0u, 0u);              // BEQ r1,x0,skip_fill
    emit_alu_i(7u, 1u, 0u, 3u);

    do_start = code_len;
    emit_alu_i(7u, 2u, 4u, 6u);                 // r2 = next_id + 6
    emit_alu_i(7u, 6u, 0u, 6u);                 // r6 = 6
    emit_alu_r(13u, 2u, 2u, 6u);                // r2 <<= 6 (entry = 384 + id*64)
    emit_alu_r(30u, 0u, 1u, 2u);                // TASK_START r1,r2
    emit_alu_i(7u, 4u, 4u, 1u);                 // next_id++
    b_jal_startloop = code_emit(0u, 0u);        // JAL loop

    skip_fill = code_len;
    emit_alu_i(7u, 6u, 0u, 0x0Eu);
    emit_alu_r(10u, 3u, 7u, 6u);                // r3 = ready bits
    b_bne_pick = code_emit(0u, 0u);             // BNE r3,x0,pick
    emit_alu_i(7u, 2u, 0u, (unsigned int)n_tasks);
    b_blt_loop = code_emit(0u, 0u);             // BLT r4,r2,loop
    emit_alu_i(7u, 1u, 0u, 0xE0u);
    emit_alu_r(10u, 2u, 7u, 1u);                // r2 = free bits
    b_beq_done = code_emit(0u, 0u);             // BEQ r2,r1,all_done
    b_jal_loop2 = code_emit(0u, 0u);            // JAL loop

    pick_pc = code_len;
    emit_alu_i(7u, 2u, 5u, 0u);                 // candidate slot = rr_ptr
    emit_alu_i(7u, 1u, 0u, 3u);                 // tries = 3
    pick_loop = code_len;
    emit_alu_i(7u, 6u, 0u, 1u);
    emit_alu_r(13u, 6u, 6u, 2u);                // mask = 1 << slot
    emit_alu_r(10u, 6u, 6u, 3u);                // AND ready
    b_bne_found = code_emit(0u, 0u);            // BNE r6,x0,pick_found
    emit_alu_i(7u, 2u, 2u, 1u);                 // slot++
    emit_alu_i(7u, 6u, 0u, 4u);
    b_bne_nowrap1 = code_emit(0u, 0u);          // BNE r2,r6,nowrap1
    emit_alu_i(7u, 2u, 0u, 1u);                 // wrap to 1
    int nowrap1_lbl = code_len;
    emit_alu_i(7u, 1u, 1u, 0xFFFFFFFFu);        // tries--
    b_bne_pickloop = code_emit(0u, 0u);         // BNE r1,x0,pick_loop
    b_jal_noready = code_emit(0u, 0u);          // JAL loop

    pick_found = code_len;
    emit_alu_i(7u, 5u, 2u, 1u);                 // rr_ptr = slot + 1
    emit_alu_i(7u, 6u, 0u, 4u);
    b_bne_nowrap2 = code_emit(0u, 0u);          // BNE r5,r6,nowrap2
    emit_alu_i(7u, 5u, 0u, 1u);                 // wrap rr_ptr to 1
    int nowrap2_lbl = code_len;
    emit_alu_i(7u, 1u, 2u, 0u);                 // r1 = selected slot

    do_disp = code_len;
    emit_alu_r(27u, 0u, 1u, 0u);                // DISPATCH r1
    j_after_disp = code_len;
    code_emit(0u, 0u);                          // JAL loop after DISPATCH
    patch_jal(j_after_disp, loop_pc - j_after_disp);

    all_done = code_len;
    emit_i(5u, 0u, 0u, 0u, 0u);                 // END

    patch_branch_at(b_blt_fill, 20u, 4u, 2u, may_fill);
    patch_jal(b_jal_skipfill, skip_fill - b_jal_skipfill);
    patch_branch_at(b_beq_s2, 18u, 1u, 0u, try_s2);
    patch_jal(b_jal_start1, do_start - b_jal_start1);
    patch_branch_at(b_beq_s3, 18u, 1u, 0u, try_s3);
    patch_jal(b_jal_start2, do_start - b_jal_start2);
    patch_branch_at(b_beq_sk3, 18u, 1u, 0u, skip_fill);
    patch_jal(b_jal_startloop, loop_pc - b_jal_startloop);
    patch_branch_at(b_bne_pick, 19u, 3u, 0u, pick_pc);
    patch_branch_at(b_blt_loop, 20u, 4u, 2u, loop_pc);
    patch_branch_at(b_beq_done, 18u, 2u, 1u, all_done);
    patch_jal(b_jal_loop2, loop_pc - b_jal_loop2);
    patch_branch_at(b_bne_found, 19u, 6u, 0u, pick_found);
    patch_branch_at(b_bne_nowrap1, 19u, 2u, 6u, nowrap1_lbl);
    patch_branch_at(b_bne_pickloop, 19u, 1u, 0u, pick_loop);
    patch_jal(b_jal_noready, loop_pc - b_jal_noready);
    patch_branch_at(b_bne_nowrap2, 19u, 5u, 6u, nowrap2_lbl);
}

static void build_softmax_task_block(unsigned int qS_ub,
                                     unsigned int qP_ub, int task_id)
{
    int loop, b_row_done, j_loop;
    int br_yield;

    code_len = 0;
    emit_alu_i(7u, 1u, 0u, qS_ub + (unsigned int)(task_id * 2 * 16));
    emit_alu_i(7u, 2u, 0u, qP_ub + (unsigned int)(task_id * 2 * 16));
    emit_alu_i(7u, 3u, 0u, 2u);
    emit_alu_i(7u, 4u, 0u, 0x20u);              // token mask bit5
    loop = code_len;
    emit_i(28u, 0u, 0x00000u, 0x20u, 0u);       // WAIT_YIELD token bit5
    emit_csr(3u, 0u, 4u, 0x814u);               // CSRRC x0, EVT, r4: take token
    emit_m(1u, 0u, 1u, 0x21000u, 0u, 1u);       // DMA128 load softmax row
    emit_i(3u, 0u, 0x21510u, 8u, 0u);           // REG_W VEC CTRL start
    emit_i(28u, 0u, 0x00000u, 2u, 0u);          // WAIT_YIELD vec_irq bit1
    emit_csr(7u, 0u, 2u, 0x814u);               // CSRRCI x0, EVT, 2: clear IRQ
    emit_m(1u, 0u, 0x21480u, 2u, 0u, 2u);       // DMA128 store softmax row
    emit_csr(2u, 0u, 4u, 0x814u);               // CSRRS x0, EVT, r4: release token
    emit_alu_i(7u, 1u, 1u, 16u);
    emit_alu_i(7u, 2u, 2u, 16u);
    emit_alu_i(7u, 3u, 3u, 0xFFFFFFFFu);
    b_row_done = emit_branch(19u, 3u, 0u, 0);   // BNE r3,x0,more
    emit_alu_r(29u, 0u, 0u, 0u);                // TASK_END
    int more_lbl = code_len;
    emit_alu_r(26u, 0u, 0u, 0u);                // YIELD
    j_loop = code_len;
    code_emit(0u, 0u);                          // JAL loop
    patch_jal(j_loop, loop - j_loop);
    patch_branch_at(b_row_done, 19u, 3u, 0u, more_lbl);
    (void)br_yield;
}

static int g_softmax_tasks_ready;
static unsigned int g_softmax_cfg_cached;

static void softmax_tasks_setup(unsigned int qS_ub, unsigned int qP_ub)
{
    int i;
    if(g_softmax_tasks_ready) return;
    build_task_dispatcher(6);
    code_upload_at(256u);
    g_softmax_cfg_pc = 256u + g_softmax_cfg_off;
    for(i = 0; i < 6; i++) {
        build_softmax_task_block(qS_ub, qP_ub, i);
        code_upload_at(384u + (unsigned int)i * 64u);
    }
    g_softmax_tasks_ready = 1;
    g_softmax_cfg_cached = 0xFFFFFFFFu;
}

static void softmax_ub(unsigned int qS_ub, int e_dot, unsigned int qP_ub)
{
    int shift = 7 + e_dot;
    unsigned int cfg = ((unsigned int)S_TOK << 8) | ((unsigned int)shift & 15u);

    softmax_tasks_setup(qS_ub, qP_ub);
    if(g_softmax_cfg_cached != cfg) {
        imem_patch_regw_pc(g_softmax_cfg_pc, 0x21500u, cfg);
        g_softmax_cfg_cached = cfg;
    }
    micro_start(256u);
    micro_wait();
    prog_idx = 0u;
}

static void build_ln_macro_ub(unsigned int cfg, unsigned int qIn_ub,
                              unsigned int hRes_ub, unsigned int hOut_ub,
                              unsigned int qOut_ub, unsigned int gamma_ub,
                              unsigned int beta_ub)
{
    int loop;
    code_len = 0;
    emit_m(1u, 0u, gamma_ub, 0x21180u, 15u, 0u);
    emit_m(1u, 0u, beta_ub, 0x21280u, 15u, 0u);
    emit_i(3u, 0u, 0x21500u, cfg, 0u);
    emit_alu_i(7u, 1u, 0u, qIn_ub);
    emit_alu_i(7u, 2u, 0u, hRes_ub);
    emit_alu_i(7u, 3u, 0u, hOut_ub);
    emit_alu_i(7u, 4u, 0u, qOut_ub);
    emit_alu_i(7u, 5u, 0u, 12u);
    loop = code_len;
    emit_m(1u, 0u, 1u, 0x21000u, 7u, 1u);
    emit_m(1u, 0u, 2u, 0x21080u, 15u, 1u);
    emit_i(3u, 0u, 0x21510u, 7u, 0u);
    emit_i(4u, 0u, 0x00000u, 2u, 0u);
    emit_m(1u, 0u, 0x21380u, 3u, 15u, 2u);
    emit_m(1u, 0u, 0x21480u, 4u, 7u, 2u);
    emit_alu_i(7u, 1u, 1u, 128u);
    emit_alu_i(7u, 2u, 2u, 256u);
    emit_alu_i(7u, 3u, 3u, 256u);
    emit_alu_i(7u, 4u, 4u, 128u);
    emit_alu_i(7u, 5u, 5u, 0xFFFFFFFFu);
    emit_branch(19u, 5u, 0u, loop - code_len);
    emit_i(5u, 0u, 0x00000u, 0u, 0u);
}

static void residual_ln_ub(unsigned int qIn_ub, int e_in, unsigned int hRes_ub,
                           unsigned int gamma_ub, unsigned int beta_ub, int e_out,
                           unsigned int hOut_ub, unsigned int qOut_ub)
{
    int a_in = 10 + e_in;
    int b_in = 10 + e_out;
    unsigned int cfg = (unsigned int)(((b_in & 15) << 4) | (a_in & 15));
    build_ln_macro_ub(cfg, qIn_ub, hRes_ub, hOut_ub, qOut_ub, gamma_ub, beta_ub);
    code_upload();
    micro_start(0u);
    micro_wait();
    prog_idx = 0u;
}

// model activations
static signed char qHidden[S_TOK*HIDDEN] __attribute__((aligned(4)));
static signed char qQ[S_TOK*HIDDEN] __attribute__((aligned(4)));
static signed char qK[S_TOK*HIDDEN] __attribute__((aligned(4)));
static signed char qV[S_TOK*HIDDEN] __attribute__((aligned(4)));
static signed char qCtx[S_TOK*HIDDEN] __attribute__((aligned(4)));
static signed char qAo[S_TOK*HIDDEN] __attribute__((aligned(4)));
static signed char qOut2[S_TOK*HIDDEN] __attribute__((aligned(4)));
static signed char qLN1[S_TOK*HIDDEN] __attribute__((aligned(4)));
static signed char qF1[S_TOK*FFN] __attribute__((aligned(4)));
static signed char qG[S_TOK*FFN] __attribute__((aligned(4)));
static signed char qS[S_TOK*S_TOK] __attribute__((aligned(4)));
static signed char qP[S_TOK*S_TOK] __attribute__((aligned(4)));
static short hQ10[S_TOK*HIDDEN] __attribute__((aligned(4)));
static short hAttnQ10[S_TOK*HIDDEN] __attribute__((aligned(4)));

int main(void)
{
    int i, h;
    unsigned int t0, t1, t_start, t_layer;

    for (i = 0; i < S_TOK*HIDDEN; i++) qHidden[i] = EMB_Q[i];
    for (i = 0; i < S_TOK*HIDDEN; i++) hQ10[i] = f2q10((float)qHidden[i] * scale2f(E_EMB));

    t_start = rdcycle();
    npu_wr(0x182Cu, 0x00010000u);   // IRQ_EN: scheduler done -> CPU IRQ
    npu_done_flag = 0u;

    // Clear padded-qS/qP and transposed-qV padding regions.
    clear_ub_low(UB_QS, 256);
    clear_ub_low(UB_QP, 256);
    clear_ub_low(UB_QV, 2048);

    // Initial activations and residual into UB.
    load_bytes_to_ub((const signed char *)qHidden, S_TOK*HIDDEN, UB_QHIDDEN);
    load_bytes_to_ub((const signed char *)hQ10, S_TOK*HIDDEN*2, UB_HQ10);

    // LayerNorm gamma/beta Q10 tables into UB.
    upload_q10_param(L0_LN1_W, UB_G_L0_LN1);
    upload_q10_param(L0_LN1_B, UB_B_L0_LN1);
    upload_q10_param(L0_LN2_W, UB_G_L0_LN2);
    upload_q10_param(L0_LN2_B, UB_B_L0_LN2);
    upload_q10_param(L1_LN1_W, UB_G_L1_LN1);
    upload_q10_param(L1_LN1_B, UB_B_L1_LN1);
    upload_q10_param(L1_LN2_W, UB_G_L1_LN2);
    upload_q10_param(L1_LN2_B, UB_B_L1_LN2);

    // All encoder + head weights loaded by scheduler microcode via master_dma.
    load_weights_dma();
    softmax_tasks_setup(UB_QS, UB_QP);
    // ---------- layer 0 ----------
    t_layer = rdcycle();
    linear_gemm_ub(HIDDEN, HIDDEN, UB_W_L0_Q, B_L0_Q, SH_L0_Q, 0, UB_QHIDDEN, UB_QQ, 0);
    linear_gemm_ub(HIDDEN, HIDDEN, UB_W_L0_K, B_L0_K, SH_L0_K, 0, UB_QHIDDEN, UB_QK, 0);
    linear_gemm_ub(HIDDEN, HIDDEN, UB_W_L0_V, B_L0_V, SH_L0_V, 0, UB_QHIDDEN, UB_QV, 1);
    for (h = 0; h < HEADS; h++) {
        attn_scores_ub(h, SH_L0_DOT, UB_QQ, UB_QK, UB_QS);
        t0 = rdcycle();
        softmax_ub(UB_QS, E_L0_DOT, UB_QP);
        t1 = rdcycle(); tc_softmax += (t1 - t0);
        attn_pv_ub(h, SH_L0_PV, UB_QP, UB_QV, UB_QCTX);
    }
    linear_gemm_ub(HIDDEN, HIDDEN, UB_W_L0_O, B_L0_WO, SH_L0_WO, 0, UB_QCTX, UB_QAO, 0);
    t0 = rdcycle();
    residual_ln_ub(UB_QAO, E_L0_AO, UB_HQ10, UB_G_L0_LN1, UB_B_L0_LN1,
                   E_L0_ATTN_LN, UB_HATTNQ10, UB_QLN1);
    t1 = rdcycle(); tc_ln += (t1 - t0);
    t0 = rdcycle();
    load_lut(GELU_LUT_L0);
    t1 = rdcycle(); tc_lut += (t1 - t0);
    linear_gemm_ub(HIDDEN, FFN, UB_W_L0_W1, B_L0_W1, SH_L0_W1, 1, UB_QLN1, UB_QG, 0);
    linear_gemm_ub(FFN, HIDDEN, UB_W_L0_W2, B_L0_W2, SH_L0_W2, 0, UB_QG, UB_QOUT2, 0);
    t0 = rdcycle();
    residual_ln_ub(UB_QOUT2, E_L0_F2, UB_HATTNQ10, UB_G_L0_LN2, UB_B_L0_LN2,
                   E_L0_OUT, UB_HQ10, UB_QHIDDEN);
    t1 = rdcycle(); tc_ln += (t1 - t0);
    print_kv("STAGE L0", (int)(rdcycle() - t_layer));

    // ---------- layer 1 ----------
    t_layer = rdcycle();
    linear_gemm_ub(HIDDEN, HIDDEN, UB_W_L1_Q, B_L1_Q, SH_L1_Q, 0, UB_QHIDDEN, UB_QQ, 0);
    linear_gemm_ub(HIDDEN, HIDDEN, UB_W_L1_K, B_L1_K, SH_L1_K, 0, UB_QHIDDEN, UB_QK, 0);
    linear_gemm_ub(HIDDEN, HIDDEN, UB_W_L1_V, B_L1_V, SH_L1_V, 0, UB_QHIDDEN, UB_QV, 1);
    for (h = 0; h < HEADS; h++) {
        attn_scores_ub(h, SH_L1_DOT, UB_QQ, UB_QK, UB_QS);
        t0 = rdcycle();
        softmax_ub(UB_QS, E_L1_DOT, UB_QP);
        t1 = rdcycle(); tc_softmax += (t1 - t0);
        attn_pv_ub(h, SH_L1_PV, UB_QP, UB_QV, UB_QCTX);
    }
    linear_gemm_ub(HIDDEN, HIDDEN, UB_W_L1_O, B_L1_WO, SH_L1_WO, 0, UB_QCTX, UB_QAO, 0);
    t0 = rdcycle();
    residual_ln_ub(UB_QAO, E_L1_AO, UB_HQ10, UB_G_L1_LN1, UB_B_L1_LN1,
                   E_L1_ATTN_LN, UB_HATTNQ10, UB_QLN1);
    t1 = rdcycle(); tc_ln += (t1 - t0);
    t0 = rdcycle();
    load_lut(GELU_LUT_L1);
    t1 = rdcycle(); tc_lut += (t1 - t0);
    linear_gemm_ub(HIDDEN, FFN, UB_W_L1_W1, B_L1_W1, SH_L1_W1, 1, UB_QLN1, UB_QG, 0);
    linear_gemm_ub(FFN, HIDDEN, UB_W_L1_W2, B_L1_W2, SH_L1_W2, 0, UB_QG, UB_QOUT2, 0);
    t0 = rdcycle();
    residual_ln_ub(UB_QOUT2, E_L1_F2, UB_HATTNQ10, UB_G_L1_LN2, UB_B_L1_LN2,
                   E_L1_OUT, UB_HQ10, UB_QHIDDEN);
    t1 = rdcycle(); tc_ln += (t1 - t0);
    print_kv("STAGE L1", (int)(rdcycle() - t_layer));

    t0 = rdcycle();
    read_ub_low_to_words(UB_HQ10, S_TOK*HIDDEN*2, (unsigned int *)hQ10);
    {
        int logit_m = task_head(hQ10);
        t1 = rdcycle(); tc_head += (t1 - t0);
        print_kv("LOGIT_M", logit_m);
    }
    t1 = rdcycle();
    print_kv("CAT total", (int)(t1 - t_start));
    print_kv("CAT axi_w_weight", (int)tc_axi_w_weight);
    print_kv("CAT weight_wait", (int)tc_wait_weight);
    print_kv("CAT init_axi", (int)tc_init_axi);
    print_kv("CAT init_wait", (int)tc_init_wait);
    print_kv("CAT axi_w_cfg", (int)tc_axi_w_cfg);
    print_kv("CAT gemm_wait", (int)tc_gemm_wait);
    print_kv("CAT attn_scores", (int)tc_attn_wait);
    print_kv("CAT attn_pv", (int)tc_pv_wait);
    print_kv("CAT softmax", (int)tc_softmax);
    print_kv("CAT ln", (int)tc_ln);
    print_kv("CAT lut", (int)tc_lut);
    print_kv("CAT head", (int)tc_head);
    print_kv("HW cycles", (int)HW_CYCLES);
    print_kv("HW npurun", (int)HW_NPURUN);
    print_kv("HW starts", (int)HW_STARTS);
    print_kv("HW axi_w", (int)HW_AXIW);
    print_kv("HW axi_r", (int)HW_AXIR);

    EXIT_REG = 0u;
    while (1) { }
}
