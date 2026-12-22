/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 * Einfall program loaded into SRAM by the loader (no external memory). */
OUTPUT_ARCH("riscv")
ENTRY(_start)
MEMORY
{
  SRAM (rwx) : ORIGIN = 0x00000000, LENGTH = 0x780
}
SECTIONS
{
  .text : { *(.text.init) *(.text .text.*) } > SRAM
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) . = ALIGN(4); } > SRAM
  .data : { _data_start = .; *(.data .data.* .sdata .sdata.*) . = ALIGN(4); _data_end = .; } > SRAM
  _data_load = _data_start;
  .bss : { _bss_start = .; *(.sbss .sbss.* .bss .bss.* COMMON) . = ALIGN(4); _bss_end = .; } > SRAM
  _stack_top = 0x780;
}
