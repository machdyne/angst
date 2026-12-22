# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Program for the debug-port test (tb_nudel.v, DEBUG_TEST): counts x5 up.
        .section .text.init
        .globl  rvtest_entry_point
rvtest_entry_point:
loop:   c.addi  x5, 1
        c.j     loop
