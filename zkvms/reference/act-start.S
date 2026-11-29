    .section .text.start,"ax",@progbits
    .balign 4
    .globl _start
    .type _start,@function
_start:
    .option push
    .option norelax
    la sp, _stack_top
    la gp, __global_pointer$
    .option pop
    tail rvtest_entry_point
    .size _start, .-_start
