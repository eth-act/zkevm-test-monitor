#include "isa_rvmodel_macros.h"

// The C test runtime reaches this halt through rvtest_pass(). The native
// _start calls bare Halt on return from main, preserving I/O vector output.
#undef RVMODEL_HALT_PASS
#define RVMODEL_HALT_PASS                       \
  li t0, 0x53534150; la a1, fromhost; sw t0, 0(a1); \
  li a0, 1; li a2, 4; li a7, 64; ecall;          \
  li a0, 0; li a7, 93; ecall;

// Panic consumes a message pointer and byte count; neither can be left to
// the register values that happened to be live when a check failed.
#undef RVMODEL_HALT_FAIL
#define RVMODEL_HALT_FAIL                                    \
  .pushsection .rodata,"a",@progbits;                        \
  1: .ascii "ACT4 self-check failed"; 2:; .popsection;        \
  lla a0, 1b; lla a1, 2b; sub a1, a1, a0; li a7, 2; ecall;
