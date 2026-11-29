/* Reference ACT4 layout. Native start enters ACT's own setup. */
OUTPUT_ARCH(riscv)
ENTRY(_start)
INPUT(/opt/zkvm-ref/host-slots.o /opt/zkvm-ref/act-start.o)
PHDRS {
  host PT_LOAD FLAGS(5);
  text PT_LOAD FLAGS(5);
  rodata PT_LOAD FLAGS(4);
  data PT_LOAD FLAGS(6);
}
SECTIONS {
  . = 0x80000000;
  .text.zkvm_host : { KEEP(*(.text.zkvm_host)) } :host
  ASSERT(SIZEOF(.text.zkvm_host) <= 4096, "reference host slots exceed their reservation")
  . = 0x80001000;
  .text.start : { KEEP(*(.text.start)) } :text
  .text.init : { *(.text.init) } :text
  .text.rvtest : { *(.text.rvtest) *(.text.rvtest.*) } :text
  .text : { *(.text.rvmodel) *(.text.rvmodel.*) *(.text .text.*) } :text =0x13000000
  . = ALIGN(4096);
  .rodata : { *(.rodata .rodata.* .srodata .srodata.* .eh_frame .eh_frame_hdr .gcc_except_table) } :rodata
  . = ALIGN(4096);
  .data : { *(.data .data.*) __global_pointer$ = . + 0x800; *(.sdata .sdata.*) *(.tohost) } :data
  .bss : { *(.sbss .sbss.* .bss .bss.* COMMON) } :data
  . = ALIGN(4096);
  _heap_start = .; _heap_end = 0x88000000;
  _stack_bottom = 0x88001000; _stack_top = 0x88101000;
  /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) }
}
