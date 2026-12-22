# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Nudel test: traps, interrupts, WFI, CSRs, RV32E register limit, bus
# errors. Every trap appends (mcause, mepc) to the signature; checks with a
# known answer write to 0xFFFFFFF8 on mismatch (see tb_nudel.v).

#define IRQ  0xFFFFFFE0
#define HALT 0xFFFFFFF0
#define FAIL 0xFFFFFFF8

# expect register == value (uses x15)
.macro EXPECT reg, val
        li      x15, \val
        beq     x15, \reg, 1f
        li      x15, FAIL
        sw      x15, 0(x15)
1:
.endm
.macro EXPECTA reg, sym
        la      x15, \sym
        beq     x15, \reg, 1f
        li      x15, FAIL
        sw      x15, 0(x15)
1:
.endm

        .section .text.init
        .globl  rvtest_entry_point
rvtest_entry_point:
        la      x1, handler
        csrw    mtvec, x1
        csrr    x2, mtvec
        EXPECTA x2, handler
        la      x4, begin_signature     # x4 = signature pointer (handler)
        csrw    mscratch, x4

# ---------------- CSR read/modify/write ----------------
        li      x1, 0x12345678
        csrrw   x2, mscratch, x1        # old = signature pointer
        EXPECTA x2, begin_signature
        csrrsi  x2, mscratch, 7
        EXPECT  x2, 0x12345678
        csrrci  x2, mscratch, 0x18
        EXPECT  x2, 0x1234567F
        csrr    x2, mscratch
        EXPECT  x2, 0x12345667
        csrw    mscratch, x4
        csrr    x2, misa
        EXPECT  x2, 0x40000014
        csrr    x2, mstatus
        EXPECT  x2, 0x00001800
        csrr    x2, mhartid
        EXPECT  x2, 0
        csrw    mepc, x1                # bit 0 forced to 0 (IALIGN 16)
        li      x1, 0x13
        csrw    mepc, x1
        csrr    x2, mepc
        EXPECT  x2, 0x12
        csrrwi  x2, mie, 0              # read, write 0
        csrsi   mie, 8                  # MSIE
        csrr    x2, mie
        EXPECT  x2, 8
        li      x1, 0x880
        csrs    mie, x1                 # MTIE, MEIE
        csrr    x2, mie
        EXPECT  x2, 0x888
        csrw    mie, x0
        csrr    x2, mip
        EXPECT  x2, 0

# ---------------- synchronous traps ----------------
        ecall
        ebreak
        c.ebreak
        .word   0x00000000              # illegal (all zero)
        .word   0xFFFFFFFF              # illegal
        .half   0x0000                  # illegal compressed (C.ADDI4SPN 0)
        .word   0x02208033              # mul x0,x1,x2: no M extension
        .word   0x01000813              # addi x16,x0,16: no x16 in RV32E
        .word   0x00080013              # addi x0,x16,0
        .half   0x4841                  # c.li x16,16
        csrr    x2, cycle               # no counters
        csrr    x2, 0x7C0               # unknown CSR
        csrw    mvendorid, x1           # write to read-only CSR
        csrr    x2, mvendorid           # read is fine
        EXPECT  x2, 0
        li      x1, 0x1001
        lw      x2, 0(x1)               # misaligned load
        lh      x2, 0(x1)
        lhu     x2, 2(x1)               # 0x1003
        sw      x2, 2(x1)               # misaligned store
        sh      x2, 0(x1)
        lb      x2, 0(x1)               # byte access: aligned
        li      x1, 0x00900000          # outside RAM: bus errors
        lw      x2, 0(x1)
        sw      x2, 0(x1)
        li      x3, 0x00900000
        la      x5, back
        jr      x3                      # instruction access fault
back:

# ---------------- interrupts ----------------
        li      x5, IRQ
        li      x6, 1                   # MSIP, disabled: no trap
        sw      x6, 0(x5)
        csrr    x2, mip
        EXPECT  x2, 8
        csrsi   mie, 8
        csrsi   mstatus, 8              # MIE: trap now
        nop
        li      x6, 6                   # MTIP + MEIP pending, MIE set
        li      x1, 0x880
        csrs    mie, x1
        sw      x6, 0(x5)               # MEI taken (priority); handler clears both
        nop
        nop
        csrr    x2, mstatus
        EXPECT  x2, 0x1888              # MIE and MPIE set again after MRET

# WFI: wake on a pending enabled interrupt even with MIE clear
        csrci   mstatus, 8
        li      x6, 2
        sw      x6, 0(x5)               # MTIP pending, MIE clear
        wfi                             # falls through
        csrr    x2, mip
        EXPECT  x2, 0x80
        li      x6, 4
        sw      x6, 0(x5)               # MTIP -> MEIP, MIE still clear
        wfi                             # wakes at once
        csrsi   mstatus, 8              # MEI taken here
        nop
        csrw    mie, x0

# ---------------- end ----------------
        li      x1, HALT
        sw      x0, 0(x1)
1:      j       1b

# ---------------- trap handler ----------------
# Appends mcause and mepc to the signature (pointer in mscratch). Faults
# resume after the instruction (resume at x5 for a fetch fault),
# interrupts clear all lines and return.
        .balign 4
handler:
        csrrw   x4, mscratch, x4
        csrr    x14, mcause
        sw      x14, 0(x4)
        csrr    x13, mepc
        sw      x13, 4(x4)
        csrr    x12, mtval
        sw      x12, 8(x4)
        addi    x4, x4, 12
        bltz    x14, h_irq
        li      x12, 1
        beq     x14, x12, h_fetch
        lhu     x12, 0(x13)             # instruction length from its low bits
        andi    x12, x12, 3
        addi    x13, x13, 2
        li      x11, 3
        bne     x12, x11, 1f
        addi    x13, x13, 2
1:      csrw    mepc, x13
        j       h_out
h_fetch:
        csrw    mepc, x5
        j       h_out
h_irq:
        li      x12, IRQ
        sw      x0, 0(x12)
h_out:
        csrrw   x4, mscratch, x4
        mret

        .data
        .balign 16
        .globl  begin_signature
begin_signature:
        .fill   128, 4, 0
        .globl  end_signature
end_signature:
