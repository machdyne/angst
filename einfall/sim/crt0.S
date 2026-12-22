# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Start code for C test programs: stack, .bss, main(), end of test.
        .section .text.init
        .globl  rvtest_entry_point
rvtest_entry_point:
        la      sp, _stack_top
        la      t0, __bss_start
        la      t1, _end
1:      bgeu    t0, t1, 2f
        sw      zero, 0(t0)
        addi    t0, t0, 4
        j       1b
2:      call    main
        li      t0, 0xFFFFFFF0
        sw      a0, 0(t0)
3:      j       3b

        .bss
        .balign 16
        .space  4096
_stack_top:
