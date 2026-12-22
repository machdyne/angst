/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 * Einfall program executing in place from SPI memory (image body at
 * 0x20000020); data and stack in SRAM below the Sechs program registers. */
OUTPUT_ARCH("riscv")
ENTRY(_start)
MEMORY
{
  XIP  (rx)  : ORIGIN = 0x20000020, LENGTH = 16M - 32
  SRAM (rwx) : ORIGIN = 0x00000000, LENGTH = 0x780
}
SECTIONS
{
  .text : { *(.text.init) *(.text .text.*) } > XIP
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) . = ALIGN(4); } > XIP
  .data : { _data_start = .; *(.data .data.* .sdata .sdata.*) . = ALIGN(4); _data_end = .; } > SRAM AT > XIP
  _data_load = LOADADDR(.data);
  .bss : { _bss_start = .; *(.sbss .sbss.* .bss .bss.* COMMON) . = ALIGN(4); _bss_end = .; } > SRAM
  _stack_top = 0x780;
}
