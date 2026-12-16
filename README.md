# GreenTransNPU

面向 Zynq-7020 的轻量 Transformer Encoder NPU 练习工程（INT8 GEMM + postproc + 统一 buffer / 内部总线规划）。

## 当前状态

- **MAC slave 已打包**（`npu_mac_top`）：`npu_mac_array` + `npu_mac_ctrl`(集成 CSR/FSM) + `npu_mac_fifo`(A/B 各 64×32b FIFO) + `npu_mac_postproc`(bias/round/shift/relu/饱和 + 256×8 GELU LUT)
- K 方向支持 8..64（`k_chunks`），支持跨 K-block 累加（`last_block`）；`c_reg` 读回 4×32 位打包 INT8
- **Unified Buffer**：`npu_ubuffer`，128KB (8192×128b)，17 位字节地址、16 位字节写使能、单口 128b，Vivado OOC 综合为 32×RAMB36E1
- **内部总线 fabric**：`npu_fabric`（当前为 4-master 轮询版，规划改为单 master 调度头 + 多 slave CSR 窗口）
- **旧 AXI4-Lite 顶壳**：`npu_top` = `axi_bus_port` + `npu_mac_top`；A/B 写地址翻译成 MAC FIFO push，其他写/读走 MAC CSR
- **真实模型 benchmark**（`bench/real`）：TinyBERT-L-2 MS-MARCO reranker（2 层, D=128, 2 heads, FFN=512, S=12）INT8 真实权重跑通；`LOGIT_M 8646`（量化参考 8.6461），Verilator 全模型约 94M cycles（含 GELU 硬件 LUT 后，较 baseline 3.29×）

## 目录结构

```
rtl/npu/
  npu_top.v             AXI4-Lite 顶层（旧壳，兼容现有驱动/bench）
  axi_bus_port.v        AXI4-Lite -> A/B FIFO push / MAC CSR 桥
  npu_mac_top.v         MAC slave 顶层（CSR 从口 + c_reg + irq）
  npu_fabric.v          内部总线（规划：单 master 地址译码 + 多 slave）
  npu_ubuffer.v         Unified Buffer 128KB（slave）
  npu_mac/              MAC 子模块
    npu_mac_array.v     4×4 INT8 PE 阵列（K 累加在 PE acc）
    npu_mac_ctrl.v      CSR + 控制 FSM（CTRL/STATUS/POST_CFG/BIAS/FIFO/LUT/C）
    npu_mac_fifo.v      A/B 32 位 FIFO（各 64 深，FWFT 读出）
    npu_mac_postproc.v  16 lane postproc（+bias/round/shift/relu/饱和 + LUT）
    npu_pp_lane.v       单 lane 后处理
    npu_pp_act_lut.v    256×8 激活 LUT（GELU 等）
tb/
  npu_top_tb.v          AXI 全流程回归（K=8/16/64，含负数/bias/LUT 间接覆盖）
  npu_ubuffer_tb.v      UB 单元 tb（byte strobe/背压/背靠背）
  npu_fabric_tb.v       fabric+UB 多 master 单元 tb
  npu_encoder_tb.v      旧一层 encoder Verilog 回归（可能已过时）
bench/
  rtl/soc_sim_top.v     picorv32 + 64KB RAM + AXI-Lite bridge + NPU（旧小型 bench）
  firmware/             C 驱动（一层小 encoder）
  scripts/              bin2hex.py / plot.py
  build.sh              一键 comp/仿真/出图
  real/                 真实 TinyBERT-L2 模型联合测试（Verilator）
    export_tinybert.py  量化/导出权重与 GELU LUT
    firmware/main.c     RV32IM 固件：2 层 encoder 全部 GEMM 走 NPU
    rtl/soc_vtop.v      Verilator SoC（1MB RAM + picorv32 + NPU）
    plot_real.py        SVG 对比图（与上一次 run 叠图）
    build_real.sh       一键导出/编译/Verilator 运行/出图
docs/
  real_model_profile.svg         当前真实模型 profile（与上次对比）
  real_model_profile_before.svg  baseline（加 GELU LUT 前）
Tools/picorv32/         裁剪 picorv32（ISC）
```

## 寄存器映射

原 AXI4-Lite 驱动地址保持兼容（`npu_top` 桥接）：

| AXI 地址 | 说明 |
|---|---|
| `0x000` | CTRL：bit0 start，bits[4:1] k_chunks（1..8），bit5 last_block |
| `0x004` | STATUS：bit0 done_sticky/irq，bit1 busy；写 bit0=1 清 done |
| `0x008` | POST_CFG：bits[4:0] shift，bit5 relu_en，bit6 act_en |
| `0x00C..0x018` | BIAS0..3（128 位 bias_vec 的 4 段） |
| `0x100..0x1FC` | 写 A FIFO（每次推一个 32 位列字；顺序 k=0..） |
| `0x200..0x2FC` | 写 B FIFO（每次推一个 32 位行字；顺序 k=0..） |
| `0x300..0x30C` | 读 c_reg 4 个 32 位片段 |
| `0x400..0x4FC` | 写激活 LUT（64 字 × 4 字节） |

MAC 本地 CSR 偏移（`npu_mac_top` 从口）：`0x040` A_FIFO push、`0x044` B_FIFO push、`0x048` FIFO_STATUS（a_count/b_count/full/empty）。

## 运行

### 功能回归（iverilog）

```bash
cd tb
iverilog -g2012 -o npu_top_check.vvp \
  ../rtl/npu/npu_mac/npu_mac_array.v \
  ../rtl/npu/npu_mac/npu_mac_fifo.v \
  ../rtl/npu/npu_mac/npu_mac_ctrl.v \
  ../rtl/npu/npu_mac/npu_pp_lane.v \
  ../rtl/npu/npu_mac/npu_pp_act_lut.v \
  ../rtl/npu/npu_mac/npu_mac_postproc.v \
  ../rtl/npu/npu_mac_top.v \
  ../rtl/npu/axi_bus_port.v \
  ../rtl/npu/npu_top.v \
  npu_top_tb.v
vvp npu_top_check.vvp
```

### 真实模型联合测试（Verilator）

需要：xPack RISC-V GCC 15.2.0、Icarus/Verilator、Python+torch/transformers（`Tools/model_env`）、Verilator（`Tools/verilator`）。

```bash
cd bench/real
bash build_real.sh     # 导出量化模型 -> 编译固件 -> Verilator 编译运行 -> SVG 对比
```

## 路线图

- [x] MAC 打包（array/ctrl+CSR/FIFO/postproc）+ 统一 buffer + 内部总线骨架
- [x] postproc 硬件 GELU LUT（真实模型 216M -> 0 CPU cycles）
- [ ] `npu_fabric` 改为单 master 调度头 + 多 slave CSR/FIFO 窗口
- [ ] `npu_schedunit` 微序列器 + 多通道 DMA + 事件等待
- [ ] `npu_vec` 向量/规约单元（LayerNorm / Softmax / 残差 / head）
- [ ] 真实模型 MiniLM-L4 / all-MiniLM-L6-v2，以及 PS7 AXI3/DMA 上板
