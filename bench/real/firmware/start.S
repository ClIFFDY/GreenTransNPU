    .section .text.init
    .globl _start
_start:
    la sp, 0x000ff000
    la t0, __bss_start
    la t1, __bss_end
1:
    bgeu t0, t1, 2f
    sw x0, 0(t0)
    addi t0, t0, 4
    j 1b
2:
    call main
    mv a0, x0
    li t0, 0x50000000
    sw a0, 0(t0)
3:
    j 3b
