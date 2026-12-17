    .section .text.init
    .globl _start
_start:
    j _reset
    .balign 16
_irq_entry:
    j _irq_handler
    .balign 16
_reset:
    la sp, 0x000ff000
    la t0, __bss_start
    la t1, __bss_end
1:
    bgeu t0, t1, 2f
    sw x0, 0(t0)
    addi t0, t0, 4
    j 1b
2:
    .word 0x0600000b        # maskirq x0, x0: unmask CPU interrupts
    call main
    mv a0, x0
    li t0, 0x50000000
    sw a0, 0(t0)
3:
    j 3b

    .balign 16
_irq_handler:
    addi sp, sp, -8
    sw t0, 0(sp)
    sw t1, 4(sp)
    li t0, 0x40001828       # NPU IRQ_STATUS (W1C)
    li t1, 0x00010000       # bit16: scheduler done
    sw t1, 0(t0)
    la t1, npu_done_flag
    sw t0, 0(t1)            # flag <- nonzero
    lw t1, 4(sp)
    lw t0, 0(sp)
    addi sp, sp, 8
    .word 0x0400000b        # retirq
