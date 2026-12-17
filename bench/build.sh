#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Toolchain paths (override with environment variables if installed elsewhere)
TOOL=${TOOLCHAIN_PREFIX:-/e/toolchains/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-}
IVERILOG=${IVERILOG:-/e/iverilog/bin/iverilog}
VVP=${VVP:-/e/iverilog/bin/vvp}
PY=${PY:-/e/miniconda3/python.exe}

RTL=../rtl/npu
mkdir -p build

echo "[1/4] compile firmware"
${TOOL}gcc -march=rv32im_zicsr -mabi=ilp32 -O2 -ffreestanding -nostdlib -nostartfiles \
    -T firmware/linker.ld -Wl,--build-id=none -Wl,-e,_start \
    firmware/start.S firmware/main.c -o build/firmware.elf
${TOOL}objcopy -O binary build/firmware.elf build/firmware.bin
${PY} scripts/bin2hex.py build/firmware.bin build/firmware.hex

echo "[2/4] compile RTL sim"
${IVERILOG} -g2012 -o build/sim.vvp \
    ../Tools/picorv32/picorv32.v \
    rtl/soc_sim_top.v \
    ${RTL}/npu_mac/npu_mac_array.v \
    ${RTL}/npu_mac/npu_mac_ctrl.v \
    ${RTL}/npu_mac/npu_pp_lane.v \
    ${RTL}/npu_mac/npu_pp_act_lut.v \
    ${RTL}/npu_mac/npu_mac_postproc.v \
    ${RTL}/npu_mac/npu_mac_fifo.v \
    ${RTL}/npu_mac_top.v \
    ${RTL}/npu_fabric.v \
    ${RTL}/npu_ubuffer.v \
    ${RTL}/npu_host_mailbox.v \
    ${RTL}/npu_axi_dma.v \
    ${RTL}/npu_schedunit_top.v \
    ${RTL}/npu_schedunit/npu_sched_pc.v \
    ${RTL}/npu_schedunit/npu_sched_imem.v \
    ${RTL}/npu_schedunit/npu_sched_cpu_decoder.v \
    ${RTL}/npu_schedunit/npu_sched_regfile.v \
    ${RTL}/npu_schedunit/npu_sched_alu.v \
    ${RTL}/npu_schedunit/npu_sched_csr.v \
    ${RTL}/npu_schedunit/npu_sched_task.v \
    ${RTL}/npu_schedunit/npu_sched_dma.v \
    ${RTL}/npu_vec_top.v \
    ${RTL}/npu_vec/npu_vec_ctrl.v \
    ${RTL}/npu_vec/npu_vec_layernorm.v \
    ${RTL}/npu_vec/npu_vec_softmax.v \
    ${RTL}/axi_bus_port.v \
    ${RTL}/npu_top.v

echo "[3/4] run simulation"
(cd build && ${VVP} sim.vvp) | tee build/run.log

echo "[4/4] draw SVG bar chart"
${PY} scripts/plot.py build/run.log build/bars.svg
