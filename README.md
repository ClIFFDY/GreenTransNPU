# GreenTransNPU

面向 Zynq-7020 的轻量 Transformer Encoder NPU 练习工程（INT8 GEMM 引擎 + picorv32 RV32IM 驱动 benchmark）。

当前已实现一个最小可用的 GEMM 加速器：

- 4×4 输出驻留 PE 阵列，INT8×INT8 → INT32 累加；K 方向支持 8..64（内部 chunk 累加在 PE 的 `acc` 中完成）
- 片上 A/B 各 64×32bit 1R1W buffer（每字 = 4 个 INT8）
- AXI4-Lite slave：`CTRL / STATUS / A / B / C` 寄存器窗口
- picorv32 + 64KB RAM + AXI4-Lite master bridge 的仿真 SoC，用于跑 C 程序驱动一层 Transformer encoder 并输出瓶颈条形图

## 目录结构

```
rtl/npu/            NPU RTL
  npu_top.v         顶层（AXI4-Lite slave）
  axi_bus_port.v    AXI4-Lite 协议 + 地址译码 + 数据分发
  npu_csr.v         status 寄存器（done_sticky）
  npu_buffer_ab.v   A/B buffer，64×32bit，1R1W 同步 SRAM
  npu_ctrl.v        控制器（start/raddr/arr_rst）
  mac_array.v       4×4 MAC 阵列（generate 展开，PE 内含 K 累加）
tb/
  npu_top_tb.v      AXI-Lite 全流程回归（K=8/16/64）
  npu_encoder_tb.v  一层 encoder 的 Verilog 版本回归
bench/
  rtl/soc_sim_top.v picorv32 + RAM + AXI-Lite bridge + NPU + 性能计数器
  firmware/         start.S / linker.ld / main.c（一层 encoder 的 C 驱动）
  scripts/          bin2hex.py / plot.py（生成 SVG 瓶颈图）
  build.sh          一键编译 + 仿真 + 出图
Tools/picorv32/     裁剪版 picorv32（picorv32.v + COPYING + README，ISC 许可）
docs/profile_sample.svg  一层 encoder 的示例瓶颈图
```

## 寄存器映射（AXI4-Lite slave，32 位）

| 地址 | 方向 | 说明 |
|---|---|---|
| `0x000` | W | `CTRL`：bit0=start，bits[4:1]=k_chunks（1..8，即 K/8） |
| `0x004` | R/W | `STATUS`：读 bit0=done_sticky；写 bit0=1 清除 |
| `0x100 + 4k` (256..508) | W | A buffer 第 k 个 32 位列字（k=0..63），`{A[3,k],A[2,k],A[1,k],A[0,k]}` |
| `0x200 + 4k` (512..764) | W | B buffer 第 k 个 32 位行字（k=0..63），`{B[k,3],B[k,2],B[k,1],B[k,0]}` |
| `0x300 + 4n` (768..828) | R | C 结果 16 个 INT32（n=0..15，`C[i,j]` 在 `i*4+j`） |

说明：`axi_bus_port` 内部译码使用地址低 12 位；完整 32 位地址高位目前忽略。

## 运行

### 1. 功能回归（iverilog）

需要 Icarus Verilog（14.0）与可选的 Verilator 无需；Linux/Windows Git Bash 均可。

```bash
cd tb
iverilog -g2012 -o npu_top_check.vvp \
  ../rtl/npu/npu_buffer_ab.v ../rtl/npu/mac_array.v ../rtl/npu/npu_ctrl.v \
  ../rtl/npu/npu_csr.v ../rtl/npu/axi_bus_port.v ../rtl/npu/npu_top.v \
  npu_top_tb.v
vvp npu_top_check.vvp
```

### 2. RV32 C 程序 + NPU encoder benchmark

需要：

- xPack RISC-V GCC 15.2.0（`riscv-none-elf-gcc`，支持 `rv32im_zicsr`）
- Icarus Verilog 14.0
- Python 3（脚本仅用标准库）

```bash
cd bench
TOOLCHAIN_PREFIX=/path/to/riscv-none-elf- \
IVERILOG=/path/to/iverilog VVP=/path/to/vvp PY=python3 \
bash build.sh
```

默认路径写在本仓库作者的 Windows 环境（E 盘），在其他机器上请用环境变量覆盖。
输出：

- `bench/build/run.log`：各阶段 `rdcycle` 计时、NPU 硬件计数器、最终输出矩阵
- `bench/build/bars.svg`：按"执行单元/阶段"（CPU/总线/NPU，预处理/后处理）着色的瓶颈条形图

## Benchmark 模型

`bench/firmware/main.c` 在 picorv32 上运行一层 Transformer Encoder：

- S=4 tokens, D=8, heads=2, head_dim=4, FFN=32
- GEMM（Q/K/V projection、QKᵀ、PV、Wo、FFN W1/W2）通过 AXI-Lite MMIO 驱动 NPU；
- Softmax/LayerNorm/GELU/量化/残差在 CPU 上做整数近似实现。

示例结果（`docs/profile_sample.svg`）：一层约 11.3 万 cycles（不含权重初始化），其中 CPU 打包/量化/向量算子占大部分，NPU 真正运算时间只有 246 cycles，AXI-Lite 读回约 17.5%——说明当前瓶颈在软件算子缺失与 PIO 总线，而非 MAC 阵列。

## 路线图

- [x] Step A：CTRL bit1 = accum，host 驱动 K 分块累加
- [x] Step B：buffer 64 字、k_chunks 写入 CTRL、控制器连续扫描 raddr
- [x] K 累加下沉到 PE `acc`（`mac_array` 内部按 k_chunks 计数，仅最后一块输出）
- [ ] 后处理单元（bias/residual/GELU/requant/clamp）+ C buffer (FIFO/ring SRAM)
- [ ] 向量/规约单元（LayerNorm / Softmax）
- [ ] 硬件 tiling 控制器 + buffer 扩容/双缓冲
- [ ] 接 AXI4 full / DMA（对接 PS7 DDR）
