#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ROOT=../..
TOOL=${TOOLCHAIN_PREFIX:-/e/toolchains/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-}
VERILATOR=${VERILATOR:-/g/project_NPU/Tools/verilator/verilator}
export VERILATOR_ROOT=${VERILATOR_ROOT:-G:/project_NPU/Tools/verilator/Library}
export PATH=/g/project_NPU/Tools/verilator/Library/bin:$PATH
MODEL_PY=${MODEL_PY:-/g/project_NPU/Tools/model_env/python.exe}
PY=${PY:-/e/miniconda3/python.exe}

echo "[1/5] export quantized model -> generated/model_data.{c,h}"
${MODEL_PY} export_tinybert.py > /dev/null

echo "[2/5] compile RV32 firmware (picorv32, 1MB RAM)"
mkdir -p build
${TOOL}gcc -march=rv32im_zicsr -mabi=ilp32 -O2 -ffreestanding -nostdlib -nostartfiles \
    -T firmware/linker.ld -Wl,--build-id=none -Wl,-e,_start \
    firmware/start.S firmware/main.c generated/model_data.c -lm -lgcc -o build/firmware.elf
${TOOL}objcopy -O binary build/firmware.elf build/firmware.bin
${PY} ../scripts/bin2hex.py build/firmware.bin firmware.hex

echo "[3/5] build Verilator SoC model"
${VERILATOR} --cc --exe --build -j 0 -O3 -Wno-fatal --top-module soc_vtop \
    rtl/soc_vtop.v rtl/picorv32_axi3_bridge.v verilator_main.cpp \
    ${ROOT}/rtl/npu/npu_mac/npu_mac_array.v \
    ${ROOT}/rtl/npu/npu_mac/npu_mac_ctrl.v ${ROOT}/rtl/npu/npu_mac/npu_pp_act_lut.v \
    ${ROOT}/rtl/npu/npu_mac/npu_pp_lane.v \
    ${ROOT}/rtl/npu/npu_mac/npu_mac_postproc.v \
    ${ROOT}/rtl/npu/npu_mac/npu_mac_fifo.v \
    ${ROOT}/rtl/npu/npu_mac_top.v ${ROOT}/rtl/npu/axi_bus_port.v \
    ${ROOT}/rtl/npu/npu_fabric.v ${ROOT}/rtl/npu/npu_ubuffer.v \
    ${ROOT}/rtl/npu/npu_host_mailbox.v ${ROOT}/rtl/npu/npu_schedunit_top.v \
    ${ROOT}/rtl/npu/npu_axi_dma.v \
    ${ROOT}/rtl/npu/npu_schedunit/npu_sched_pc.v \
    ${ROOT}/rtl/npu/npu_schedunit/npu_sched_imem.v \
    ${ROOT}/rtl/npu/npu_schedunit/npu_sched_cpu_decoder.v \
    ${ROOT}/rtl/npu/npu_schedunit/npu_sched_regfile.v \
    ${ROOT}/rtl/npu/npu_schedunit/npu_sched_alu.v \
    ${ROOT}/rtl/npu/npu_schedunit/npu_sched_csr.v \
    ${ROOT}/rtl/npu/npu_schedunit/npu_sched_task.v \
    ${ROOT}/rtl/npu/npu_schedunit/npu_sched_dma.v \
    ${ROOT}/rtl/npu/npu_vec_top.v \
    ${ROOT}/rtl/npu/npu_vec/npu_vec_ctrl.v \
    ${ROOT}/rtl/npu/npu_vec/npu_vec_layernorm.v \
    ${ROOT}/rtl/npu/npu_vec/npu_vec_softmax.v \
    ${ROOT}/rtl/npu/npu_top.v /g/project_NPU/Tools/picorv32/picorv32.v \
    -CFLAGS "-O2"

echo "[4/5] run real-model inference (keep previous log for comparison)"
if [ -f run.log ]; then cp run.log run_prev.log; fi
timeout 300 ./obj_dir/Vsoc_vtop.exe | tee run.log

echo "[5/5] plot SVG (current vs previous)"
${PY} plot_real.py run.log build/real_bars.svg run_prev.log
