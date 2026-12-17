# NPU 驱动说明 / 编程手册

面向 Zynq-7020 的内部 NPU 软件视角说明，覆盖总线窗口、调度器指令、MAC/Vector MMIO 和常用 C 代码片段。

## 1. 外部 AXI4-Lite 地址窗口

CPU 通过 `npu_top` 的 AXI3 full slave（兼容 Zynq-7000 PS GP1：32-bit 数据、32-bit 地址、12-bit ID，支持 INCR/FIXED/WRAP burst）访问 NPU，地址低 13 位有效。

| AXI 偏移 | 目标 | 说明 |
|---|---|---|
| `0x0000..0x0FFF` | `npu_host_mailbox` | 4KB 共享邮箱，`host` 32-bit 读写 |
| `0x1000..0x1FFF` | `npu_schedunit_top` | 指令流 + 调度器 CSR |

`npu_top` 内部还有一条 `npu_fabric` 内部总线，只有 `npu_schedunit` 是 master。UB 已扩为 512KB（32768×128b，128/140 个 RAMB36E1），内部地址为 20-bit；为兼容旧 MMIO，UB 分为两个窗口（逻辑上连续 512KB）：

| Fabric 地址 | Slave | 说明 |
|---|---|---|
| `0x00000..0x1FFFF` | `npu_ubuffer` 低窗口 | UB 逻辑偏移 `0x00000..0x1FFFF`（原 128KB） |
| `0x20000..0x20FFF` | `npu_mac_top` | MAC CSR / FIFO / c_reg / LUT |
| `0x21000..0x21FFF` | `npu_vec_top` | Vector MMIO |
| `0x22000..0x22FFF` | `npu_host_mailbox` | mailbox 的 NPU 侧视图（4KB） |
| `0x23000..0x23FFF` | `npu_axi_dma` | master DMA CSR（DDR↔UB，接 PS7 HP AXI3） |
| `0x40000..0x9FFFF` | `npu_ubuffer` 高窗口 | UB 逻辑偏移 `0x20000..0x7FFFF`（新增 384KB） |

> 高窗口地址超过原 18-bit 立即数字段；微码可使用 aux 寄存器操作数（GPR 取低 20 位）访问。DMA/fabric 地址通路已拓宽到 20-bit。

> Mailbox 的 CPU 偏移 `X` 等于 NPU 侧 fabric 地址 `0x22000 + X`。

## 2. CPU 侧 C 基础函数

```c
#define NPU_BASE 0x40000000u

static inline void npu_wr(unsigned addr, unsigned data)
{
    *(volatile unsigned int *)(NPU_BASE + addr) = data;
}

static inline unsigned npu_rd(unsigned addr)
{
    return *(volatile unsigned int *)(NPU_BASE + addr);
}
```

## 3. 调度器 / Schedunit

调度器是 CPU 化单发射流水线：PC → IMEM 取指 → decoder 寄存器 → regfile 组合读 → ALU / DMA；DMA 是内部 fabric 唯一的 master。程序常驻 256×64-bit IMEM。

### 3.1 CSR（AXI 偏移）

对应 sched 本地 `0x800` 起：

| AXI 偏移 | CSR | 说明 |
|---|---|---|
| `0x1800` | `CTRL` | 写 bit0=1 启动（PC 装入 `START_PC`）；bit1=1 清 done sticky |
| `0x1804` | `STATUS` | 读：bit0 done sticky，bit1 busy |
| `0x1808` | `PACK_STRIDE` | bits[15:0] 行跨度（字节），给 `PACK4` 用 |
| `0x180C` | `START_PC` | bits[7:0] 启动 PC（指令索引） |
| `0x1810` | `OUT_STRIDE` | bits[15:0] DMA32 scatter 输出行/列跨度（字节） |
| `0x1814` | `EVT` | bits[15:0] 调度器事件 pending（硬件上升沿锁存；写 1 清） |
| `0x1818` | `IMEM_PAGE` | bits[1:0] IMEM 页选择 |
| `0x181C` | `DMA_STATUS` | 调度 DMA 队列计数/busy |
| `0x1820` | `TASK_STATUS` | `[3:0]` ready、`[7:4]` free、`[11:8]` running、`[15:12]` waiting |
| `0x1824` | `TASK_CUR` | bits[1:0] 当前任务槽位 |
| `0x1828` | `IRQ_STATUS` | 给 CPU 的中断状态（W1C）：`[4:0]` 硬件 EVT 源（0 MAC / 1 VEC / 2 AXI DMA / 3 sched DMA ch0 / 4 ch1），bit16 调度器 done |
| `0x182C` | `IRQ_EN` | 给 CPU 的中断使能：位定义同 `IRQ_STATUS`；电平中断输出 `irq` 为 `IRQ_STATUS` 与 `IRQ_EN` 按位与后的归约或 |

`npu_top` 输出 `irq` 电平中断到 CPU（Zynq 上接 PS IRQ_F2P / GIC）。`IRQ_STATUS[4:0]` 只在对应 EVT 源上升沿置位，`IRQ_STATUS[16]` 在调度器 END/非法停机时置位；软件 token（EVT bit5）不会产生 CPU 中断。CPU 在中断服务程序中写 `IRQ_STATUS` 对应位 W1C 清中断。真实固件把 `sched_wait()` / `micro_wait()` 改为等中断标志（`IRQ_EN=0x10000`），不再轮询 `STATUS`。

### 3.2 程序加载与启动

IMEM 共 256 条指令，每条 64-bit；host 用 32-bit AXI 写两次：

- 指令 `idx` 低 32 位写到 AXI `0x1000 + idx*8`
- 指令 `idx` 高 32 位写到 AXI `0x1004 + idx*8`

写完整 32-bit 字（`wstrb=4'hF`）。加载后写 `START_PC`，再写 `CTRL bit0=1` 启动；轮询 `STATUS bit0` 等 done，`CTRL bit1=1` 清 done。

```c
static void sched_inst_wr(unsigned idx, unsigned int lo, unsigned int hi)
{
    npu_wr(0x1000u + idx * 8u, lo);
    npu_wr(0x1004u + idx * 8u, hi);
}

static void sched_start(unsigned pc)
{
    npu_wr(0x180Cu, pc);
    npu_wr(0x1800u, 1u);
}

static void sched_wait(void)
{
    while ((npu_rd(0x1804u) & 1u) == 0u) { }
}

static void sched_clear(void)
{
    npu_wr(0x1800u, 2u);
}
```

### 3.3 指令编码

#### M-format（DMA / PACK4）

| 位 | 字段 | 说明 |
|---|---|---|
| `[63:59]` | opcode | 5-bit |
| `[58:56]` | mode | 3-bit |
| `[55:38]` | src | 18-bit fabric 字节地址或寄存器控制 |
| `[37:20]` | dst | 18-bit fabric 字节地址或寄存器控制 |
| `[19:7]` | len | 13-bit 次数/字数减 1 或寄存器控制 |
| `[6:0]` | aux | `aux[0]`=src 取寄存器，`aux[1]`=dst 取寄存器，`aux[2]`=len 取寄存器 |

aux 位为 1 时，对应字段低 3 位是 GPR 号 R0..R7（字段其余高位忽略），操作数取该寄存器低 18/13 位；aux 位为 0 时字段本身作为大立即数。

```c
static void sched_m(unsigned idx, unsigned op, unsigned mode, unsigned src,
                    unsigned dst, unsigned len, unsigned aux)
{
    unsigned int lo, hi;
    lo = ((dst & 0xFFFu) << 20) | ((len & 0x1FFFu) << 7) | (aux & 0x7Fu);
    hi = ((op & 0x1Fu) << 27) | ((mode & 7u) << 24)
       | ((src & 0x3FFFFu) << 6) | ((dst >> 12) & 0x3Fu);
    sched_inst_wr(idx, lo, hi);
}
```

#### I-format（REG_W / WAIT_EVT / END）

| 位 | 字段 | 说明 |
|---|---|---|
| `[63:59]` | opcode | 5-bit |
| `[58:56]` | mode | 3-bit |
| `[55:38]` | addr | 18-bit fabric 字节地址 |
| `[37:6]` | imm | 32-bit 立即数；WAIT_EVT 用 imm[15:0] 作事件掩码 |
| `[5:0]` | aux | `REG_W`: `aux[0]`=imm 取寄存器（imm 字段低 3 位为 GPR 号），`aux[1]`=addr 取寄存器（addr 字段低 3 位为 GPR 号） |

```c
static void sched_i(unsigned idx, unsigned op, unsigned mode, unsigned addr,
                    unsigned imm, unsigned aux)
{
    unsigned int lo, hi;
    lo = ((imm & 0x03FFFFFFu) << 6) | (aux & 0x3Fu);
    hi = ((op & 0x1Fu) << 27) | ((mode & 7u) << 24)
       | ((addr & 0x3FFFFu) << 6) | ((imm >> 26) & 0x3Fu);
    sched_inst_wr(idx, lo, hi);
}
```

#### ALU / Branch / JAL 格式

| 位 | 字段 | 说明 |
|---|---|---|
| `[63:59]` | opcode | 5-bit |
| `[58:56]` | rd | 目的 GPR（R0 恒为 0，写 R0 被忽略） |
| `[55:53]` | rs1 | 源 GPR 1 |
| `[52:50]` | rs2 | 源 GPR 2 |
| `[49:18]` | imm | 32-bit 立即数；分支/JAL 为相对当前指令 PC 的有符号字偏移 |
| `[17:0]` | - | 保留 |

```c
static void sched_alu64(unsigned idx, unsigned op, unsigned rd,
                        unsigned rs1, unsigned rs2, unsigned imm)
{
    unsigned long long instr;
    instr = ((unsigned long long)(op & 0x1Fu) << 59)
          | ((unsigned long long)(rd & 7u) << 56)
          | ((unsigned long long)(rs1 & 7u) << 53)
          | ((unsigned long long)(rs2 & 7u) << 50)
          | ((unsigned long long)imm << 18);
    sched_inst_wr(idx, (unsigned int)instr, (unsigned int)(instr >> 32));
}
```

### 3.4 指令集

| opcode | 名字 | 格式 | 行为 |
|---:|---|---|---|
| 0 | `NOP` | - | 空操作 |
| 1 | `DMA128` | M | `src -> dst`，连续搬 `len+1` 个 128-bit beat，src/dst 每次 +16 |
| 2 | `DMA32` | M | mode0：读 128b 源，拆 4 个 32b 写到固定 `dst`（FIFO push）；mode1：同上但 `dst` 每字 +4；mode2：从 `src` 每字 +4 读设备 32b，打包 128b 写到 `dst`；mode3：读 4 个 32b（如 c_reg），按 `OUT_STRIDE` 分散写 4 个 32b（4×4 tile 行主序写回 UB）；mode6：读 4 个 32b 后按 4×4 转置并分散写到 `dst + j*OUT_STRIDE`（用于 V^T 写回 UB）；`len+1` 为 32-bit 字数 |
| 3 | `REG_W` | I | 把 `imm[31:0]` 写到 fabric 地址 `addr`（低 4 字节写使能）；支持 aux 寄存器操作数 |
| 4 | `WAIT_EVT` | I | 等 `(evt & imm[15:0]) != 0`；`evt` bit0=MAC irq，bit1=Vector irq |
| 5 | `END` | I | 停止调度器并置 done sticky |
| 6 | `PACK4` | M | 4 行原始 int8 打包：见 3.5 |
| 7 | `ADDI` | ALU | `R[rd] = R[rs1] + imm` |
| 8 | `ADD` | ALU | `R[rd] = R[rs1] + R[rs2]` |
| 9 | `SUB` | ALU | `R[rd] = R[rs1] - R[rs2]` |
| 10 | `AND` | ALU | 按位与 |
| 11 | `OR` | ALU | 按位或 |
| 12 | `XOR` | ALU | 按位异或 |
| 13 | `SLL` | ALU | 逻辑左移，移位量 `R[rs2][4:0]` |
| 14 | `SRL` | ALU | 逻辑右移，移位量 `R[rs2][4:0]` |
| 15 | `SRA` | ALU | 算术右移，移位量 `R[rs2][4:0]` |
| 16 | `SLT` | ALU | 有符号小于置 1 |
| 17 | `SLTU` | ALU | 无符号小于置 1 |
| 18 | `BEQ` | ALU | 相等分支 |
| 19 | `BNE` | ALU | 不等分支 |
| 20 | `BLT` | ALU | 有符号小于分支 |
| 21 | `BGE` | ALU | 有符号大于等于分支 |
| 22 | `BLTU` | ALU | 无符号小于分支 |
| 23 | `BGEU` | ALU | 无符号大于等于分支 |
| 24 | `JAL` | ALU | 跳转，`R[rd] = 当前指令PC + 1`（字索引），目标 `PC + imm` |

DMA 类指令发射后核心保持 PC 并冻结译码，直到 DMA 完成；`WAIT_EVT` 未命中时同样冻结。分支/JAL 成立时冲刷刚取出的下一条指令，形成 1 拍 bubble。未定义 opcode（>24）会停止核心并置 done。

### 3.5 `PACK4`（4 行字节转置打包）

用于把行优先 int8 激活直接喂 MAC FIFO，替代 CPU pack。

- 行数固定 4
- `src`：第 0 行起始字节地址
- 行跨度：sched CSR `PACK_STRIDE`（AXI `0x1808`），第 r 行地址 = `src + r * PACK_STRIDE`
- `len`：输出 32-bit packed word 个数减 1
- 每 16 个 k 读 4 行各 1 个 128-bit beat（每行 16 字节）
- 转置后 word k = `{row3[k], row2[k], row1[k], row0[k]}`（byte0=row0）
- mode0：每个 32-bit word 写到固定 `dst`（如 MAC A FIFO `0x20040`、B FIFO `0x20044`）
- mode1：每 4 个 packed word 合成 128-bit 字写到 `dst`，`dst` 每次 +16（`len+1` 需为 4 的倍数，可缓存 packed 数据到 UB/mailbox）

```c
// 设置 4 行跨度 = 128 字节
npu_wr(0x1808u, 128u);

// 原始 4 行 int8 在 mailbox base 0x22000，K=64 -> 64 个 packed word
sched_m(0u, 6u, 0u, 0x22000u, 0x20040u, 63u, 0u);
sched_i(1u, 5u, 0u, 0x00000u, 0u, 0u);   // END
sched_start(0u);
sched_wait();
sched_clear();
```

### 3.6 AXI Master DMA（DDR ↔ UB）

`npu_axi_dma` 通过内部 fabric 窗口 `0x23000..0x23FFF` 接受 scheduler 的 CSR 命令，数据面为：

- 上游：fabric 128-bit CSR slave（scheduler 通过 `REG_W` 写）
- 下游：UB 128-bit master（与 scheduler 共享 UB，scheduler 高优先级）
- 外部：PS7 HP0~HP3 的 AXI3 master（64-bit 数据、32-bit 地址、6-bit ID，INCR burst）

| Local 偏移 | CSR | 说明 |
|---|---|---|
| `0x000` | `CTRL` | bit0=`start`，bit1=`clear done/error` |
| `0x004` | `STATUS` | bit0=`busy`，bit1=`done`，bit2=`error` |
| `0x008` | `SRC_ADDR` | mode0：DDR 源地址；mode1：UB 源地址（logical） |
| `0x00C` | `DST_ADDR` | mode0：UB 目标地址（logical）；mode1：DDR 目标地址 |
| `0x010` | `LEN` | 字节数，要求 16 字节对齐 |
| `0x014` | `MODE` | bit0：0=`DDR→UB`，1=`UB→DDR` |

调度器微码可以用 `REG_W` 写上述寄存器，然后 `WAIT_EVT` 等 `evt[2]=dma_irq`。当前每次搬运支持 16 字节对齐地址、长度 16 字节倍数，单次 AXI3 burst 最多 128 字节并自动按 4KB 边界切分。

PS7 缓存一致性：HP 口与 ARM D-cache 不一致。DDR→UB 前 CPU 需要 clean/flush 源缓冲区（如 `Xil_DCacheFlushRange` / `DCCMVAC`，或放 non-cacheable 区）；UB→DDR 后 CPU 读结果前需要 invalidate（如 `Xil_DCacheInvalidateRange`）。当前固件对只读权重调用 `dma_cache_clean` 钩子，真实 PS7 上将其替换为上述 BSP cache 维护函数。

## 4. MAC 组（fabric 地址 `0x20000..0x20FFF`）

| Fabric 地址 | 名字 | 行为 |
|---|---|---|
| `0x20000` | `CTRL` (写) | bit0 start；bits[4:1] `k_chunks`；bit5 `last_block`（最后一次 K 块完成后触发 postproc/irq） |
| `0x20004` | `STATUS` (读) | bit0 done/irq sticky，bit1 busy |
| `0x20008` | `POST_CFG` | bits[4:0] shift；bit5 relu；bit6 act LUT 使能 |
| `0x2000C..0x20018` | `BIAS0..3` | 4×32-bit bias 向量 |
| `0x20040` | A FIFO push | 每次 32-bit 写推入一个 `{A3,A2,A1,A0}` word |
| `0x20044` | B FIFO push | 每次 32-bit 写推入一个 `{B3,B2,B1,B0}` word |
| `0x20048` | FIFO_STATUS | 计数/full/empty |
| `0x20300..0x2030C` | `c_reg` (读) | 4×32-bit，每字 4 个 int8 结果 |
| `0x20400..0x204FC` | LUT (写) | 64×32-bit 激活 LUT 表项（4 bytes/字） |

典型 K=64 GEMM tile（原始 A 在 mailbox 某处）：

```c
// 1) POST_CFG
sched_i(3u, 0u, 0x20008u, ((unsigned)act << 6) | ((unsigned)shift & 31u), 0u);
// 2) A 走 PACK4 -> A FIFO；B 从 mailbox 0x22800 走 DMA32 -> B FIFO
sched_m(6u, 0u, 0x22000u, 0x20040u, 63u, 0u);
sched_m(2u, 0u, 0x22800u, 0x20044u, 63u, 0u);
// 3) 启动：k_chunks=8, last_block=1, start=1
sched_i(3u, 0u, 0x20000u, (8u << 1) | 32u | 1u, 0u);
// 4) 等 MAC irq（evt[0]）
sched_i(4u, 0u, 0x00000u, 1u, 0u);
// 5) 读 4 个 c_reg 字到 mailbox 0x22900（DMA32 mode2）
sched_m(2u, 2u, 0x20300u, 0x22900u, 3u, 0u);
// 6) END
sched_i(5u, 0u, 0x00000u, 0u, 0u);
sched_wait();
sched_clear();
```

## 5. Vector 组（fabric 地址 `0x214..`，基址 `0x21000`）

D=128 行模式，内部 Q10 定点（10 位小数），16 slice × 8 lane。

### 5.1 MMIO 地址（fabric = `0x21000 + local`）

| Local | 内容 | 宽度/格式 |
|---|---|---|
| `0x000..0x07F` | `Q_IN` | 8×128-bit = 128×int8 |
| `0x080..0x17F` | `H_RES` | 16×128-bit = 128×Q10（16-bit） |
| `0x180..0x27F` | `GAMMA` | 16×128-bit = 128×Q10 |
| `0x280..0x37F` | `BETA` | 16×128-bit = 128×Q10 |
| `0x380..0x47F` | `H_OUT` | 16×128-bit = 128×Q10 |
| `0x480..0x4FF` | `Q_OUT` | 8×128-bit = 128×int8 |
| `0x500` | `SHIFT_CFG` | bits[3:0]=`a_in`，bits[7:4]=`b_in`，bits[12:8]=`row_len`（softmax 行元素数，1..16） |
| `0x510` | `CTRL` | 写触发 start；`bus_wdata[4:3]` op（`0`=LAYERNORM，`1`=SOFTMAX）；`bus_wdata[2:0]` LN flags |
| `0x520` | `STATUS` | 读：bits[1:0] state（0 IDLE/1 RUN/2 DONE） |

`a_in = 10 + e_in`，`b_in = 10 + e_out`。

`CTRL` 低 5 位：

| bit | 名字 | 行为 |
|---:|---|---|
| 4:3 | `op` | `0`=VEC_LAYERNORM，`1`=VEC_SOFTMAX |

`CTRL` LN flags：

| bit | 名字 | 行为 |
|---:|---|---|
| 0 | `res_en` | 1=块①加 `H_RES` 残差；0=不加 |
| 1 | `a_en` | 1=按 `a_in` 左移反量化；0=不移 |
| 2 | `b_en` | 1=按 `b_in` 右移量化 `Q_OUT`；0=不移 |

### 5.2 总线/完成规则

- IDLE：读写都响应
- RUN：只有 CSR 读响应；数据读写请求 `bus_req_ready=0`
- DONE：只有读响应；`irq=1`（接 scheduler `evt[1]`）
- LAYERNORM：必须把 16 个 `H_OUT` 字和 8 个 `Q_OUT` 字全部读完才回 IDLE、清 irq
- SOFTMAX：输入放 `Q_IN` word0（最多 16 个 int8 score），`a_in = 10 + e_dot - 3` 为 score 转 Q10 移位，`row_len` 为有效元素数；结果写 `Q_OUT` word0，只读完 `Q_OUT` word0 就回 IDLE、清 irq；`H_RES/GAMMA/BETA/H_OUT` 不使用

### 5.3 常用序列

```c
// gamma/beta 预先 packing 到 mailbox 0x180/0x280（各 64 个 32-bit 字，两个字=2个Q10）
// 每个 LN 调用先拷贝一次：
sched_m(1u, 0u, 0x22180u, 0x21180u, 15u, 0u);  // gamma 256B -> vec
sched_m(1u, 0u, 0x22280u, 0x21280u, 15u, 0u);  // beta  256B -> vec

// 配置 shift 并启动一次 128 元素行 LN：
sched_i(3u, 0u, 0x21500u, ((unsigned)b_in << 4) | (unsigned)a_in, 0u);
// 写 CTRL start flags, flags=7 表示 res_en/a_en/b_en 全开
sched_i(3u, 0u, 0x21510u, 7u, 0u);
// 等 vec irq（evt[1]）
sched_i(4u, 0u, 0x00000u, 2u, 0u);
// 把 H_OUT(16×128b) 和 Q_OUT(8×128b) 搬回 mailbox
sched_m(1u, 0u, 0x21380u, 0x22380u, 15u, 0u);
sched_m(1u, 0u, 0x21480u, 0x22480u, 7u, 0u);
```

## 6. 常用 C 调法要点

- 调度器指令按顺序在 8 深度 FIFO 里执行；一个 batch 用 `END` 结尾，`sched_wait()` 等 done，`sched_clear()` 清 done 后可发下一批。
- `DMA128` 搬运 `len+1` 个 16-byte beat；`DMA32`/`PACK4` 的 `len` 是 32-bit word 数减 1。
- `WAIT_EVT`：MAC done 用 mask `1`；Vector done 用 mask `2`；可在 `imm` 里同时置多个 bit 等任一事件。
- CPU 侧要等 scheduler 完成后再覆盖 mailbox 数据；scheduler 还在读 mailbox 时 CPU 写会被 mailbox 仲裁反压，但最好还是按 `wait_done` 顺序组织。
- 当前 `npu_vec_top` 的 D=128 一次处理一行 128 元素，RUN 期间不接受新参数；多行需要逐行等待/读取。
- Vector 数据布局和 mailbox 一样是小端：`Q_IN` 8 个 128-bit 字按字节顺序装 128 个 int8；`H_RES/GAMMA/BETA/H_OUT` 16 个字按每字 8 个 signed 16-bit Q10 排列；`Q_OUT` 8 个字每字 16 个 int8。
