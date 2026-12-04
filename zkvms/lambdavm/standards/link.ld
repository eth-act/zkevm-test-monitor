/* Match LambdaVM's native guest layout: use low addresses for the ELF,
   leave [_end, 0xC0000000) to the allocator, and do not load anything in
   the private-input area at 0xFF000000. The VM sets sp to
   0xFFFFFFFFFFFFFFF0; LambdaVM's _start calls main and then halts. */
OUTPUT_ARCH(riscv)
ENTRY(_start)
/* ENTRY sets the PC; EXTERN extracts _start and its native DMA functions
   even when the guest has already supplied weak memory symbols. Pull the
   software memcmp via its unique alias for the same reason. */
EXTERN(_start lambdavm_memcmp)

MEMORY
{
  ram (rwx) : ORIGIN = 0x10000, LENGTH = 0xC0000000 - 0x10000
}

/* The VM decodes every word of an executable segment. Keep data out of
   that segment and fill any alignment between text sections with NOPs. */
PHDRS
{
  text PT_LOAD FLAGS(5);
  data PT_LOAD FLAGS(6);
}

SECTIONS
{
  .text : {
    *(.text.init .text .text.*)
  } > ram :text =0x13000000

  .rodata ALIGN(0x1000) : {
    *(.rodata .rodata.* .srodata .srodata.*)
  } > ram :data
  .data : {
    *(.data .data.* .sdata .sdata.* .got .got.* .tohost)
  } > ram :data
  .bss (NOLOAD) : ALIGN(16) {
    __bss_start = .;
    *(.bss .bss.* .sbss .sbss.* COMMON)
    . = ALIGN(16);
    __bss_end = .;
  } > ram :data
  _end = .;

  /DISCARD/ : { *(.eh_frame .eh_frame.* .eh_frame_hdr) }
}
