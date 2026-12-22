# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Start code for Einfall programs: stack, .data copy, .bss clear, main().
        .section .text.init
        .globl  _start
_start:
        la      sp, _stack_top
        la      t0, _data_load
        la      t1, _data_start
        la      t2, _data_end
1:      bgeu    t1, t2, 2f
        lw      a0, 0(t0)
        sw      a0, 0(t1)
        addi    t0, t0, 4
        addi    t1, t1, 4
        j       1b
2:      la      t0, _bss_start
        la      t1, _bss_end
3:      bgeu    t0, t1, 4f
        sw      zero, 0(t0)
        addi    t0, t0, 4
        j       3b
4:      call    main
5:      li      a0, 0
        li      a1, 0
        call    wait_forever
        j       5b

        .weak   wait_forever
wait_forever:                           # sleep with nothing to wake for
        li      t0, 0x40000020
        sw      zero, 0(t0)             # WAKE = 0
        sw      zero, 4(t0)             # TIMEOUT = 0
        lw      t1, 8(t0)               # SLEEP (until a master halts us)
        j       wait_forever
