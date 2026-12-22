/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 * Machdyne BASIC on Einfall: as link_xip.ld, with BASIC's REG 0-15
 * (basic_regs, built with -fdata-sections) placed on the Sechs program
 * registers 0x80-0x8F = SRAM 0x780. */
OUTPUT_ARCH("riscv")
ENTRY(_start)
MEMORY
{
  XIP  (rx)  : ORIGIN = 0x20000020, LENGTH = 16M - 32
  SRAM (rwx) : ORIGIN = 0x00000000, LENGTH = 0x780
  PREG (rw)  : ORIGIN = 0x00000780, LENGTH = 0x80
}
SECTIONS
{
  .text : { *(.text.init) *(.text .text.*) } > XIP
  .rodata : { *(.rodata .rodata.* .srodata .srodata.*) . = ALIGN(4); } > XIP
  .progregs (NOLOAD) : { *(.bss.basic_regs .sbss.basic_regs) } > PREG
  .data : { _data_start = .; *(.data .data.* .sdata .sdata.*) . = ALIGN(4); _data_end = .; } > SRAM AT > XIP
  _data_load = LOADADDR(.data);
  .bss : { _bss_start = .; *(.sbss .sbss.* .bss .bss.* COMMON) . = ALIGN(4); _bss_end = .; } > SRAM
  _stack_top = 0x780;
  _stack_room = _stack_top - _bss_end;
  ASSERT(_stack_room >= 256, "less than 256 bytes of stack")
}
