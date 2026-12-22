#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
"""
nudel_iss: instruction-set simulator for Nudel (RV32EC + Zicsr, machine
mode), written from the RISC-V specifications as the reference model for
the RTL. Compressed instructions are executed directly (not expanded) so
that the model does not share the RTL's expansion logic.

Test-bench memory map (same as sim/tb_nudel.v):
  0x0000_0000  RAM (MEM_SIZE bytes)
  0xFFFF_FFE0  write: interrupt lines (bit 0 MSIP, 1 MTIP, 2 MEIP)
  0xFFFF_FFF0  write: end of test
  0xFFFF_FFF8  write: failed check in the test program (counted)
  anything else: bus error (access fault)

Implementation choices mirrored from the RTL (all permitted by the
specification): misaligned loads/stores trap, mtval is always 0, mtvec is
direct mode only, mcause keeps bit 31 and bits 3:0, unknown CSRs and writes
to read-only CSRs are illegal, no counters.

Usage: nudel_iss.py prog.bin [--trace pcs.txt] [--sig begin end sig.txt]
                    [--regs regs.txt] [--max N]
"""
import sys, argparse

MEM_SIZE = 8 * 1024 * 1024
IRQ_ADR  = 0xFFFFFFE0
HALT_ADR = 0xFFFFFFF0
FAIL_ADR = 0xFFFFFFF8
M32 = 0xFFFFFFFF


def sx(v, bits):
    v &= (1 << bits) - 1
    return v - (1 << bits) if v >> (bits - 1) else v


class Trap(Exception):
    def __init__(self, code, intr=False):
        self.code, self.intr = code, intr


class Halt(Exception):
    pass


class Nudel:
    def __init__(self, image):
        self.mem = bytearray(MEM_SIZE)
        self.mem[:len(image)] = image
        self.x = [0] * 16
        self.pc = 0
        self.mie_b = self.mpie = 0
        self.msie = self.mtie = self.meie = 0
        self.mc_int, self.mc_code = 0, 0
        self.mscratch = self.mepc = self.mtvec = 0
        self.irq = 0          # bit 0 MSIP, 1 MTIP, 2 MEIP
        self.wfi = False
        self.fails = 0

    # ---------------- registers ----------------
    def rx(self, r):
        if r > 15:
            raise Trap(2)
        return self.x[r] if r else 0

    def wx(self, r, v):
        if r > 15:
            raise Trap(2)
        if r:
            self.x[r] = v & M32

    # ---------------- memory ----------------
    def load(self, a, n):
        if a % n:
            raise Trap(4)
        if a + n <= MEM_SIZE:
            return int.from_bytes(self.mem[a:a + n], 'little')
        raise Trap(5)

    def store(self, a, n, v):
        if a % n:
            raise Trap(6)
        if a + n <= MEM_SIZE:
            self.mem[a:a + n] = (v & ((1 << (8 * n)) - 1)).to_bytes(n, 'little')
        elif a == IRQ_ADR and n == 4:
            self.irq = v & 7
        elif a == FAIL_ADR and n == 4:
            self.fails += 1
        elif a == HALT_ADR and n == 4:
            raise Halt()
        else:
            raise Trap(7)

    def fetch16(self, a):
        if a + 2 <= MEM_SIZE:
            return int.from_bytes(self.mem[a:a + 2], 'little')
        raise Trap(1)

    # ---------------- CSRs ----------------
    def csr_read(self, c):
        if c == 0x300: return (3 << 11) | (self.mpie << 7) | (self.mie_b << 3)
        if c == 0x301: return 0x40000014
        if c == 0x304: return (self.meie << 11) | (self.mtie << 7) | (self.msie << 3)
        if c == 0x305: return self.mtvec
        if c == 0x340: return self.mscratch
        if c == 0x341: return self.mepc
        if c == 0x342: return (self.mc_int << 31) | self.mc_code
        if c == 0x343: return 0
        if c == 0x344: return (((self.irq >> 2) & 1) << 11) | (((self.irq >> 1) & 1) << 7) | ((self.irq & 1) << 3)
        if 0xF11 <= c <= 0xF15: return 0
        raise Trap(2)

    def csr_write(self, c, v):
        v &= M32
        if c == 0x300: self.mie_b, self.mpie = (v >> 3) & 1, (v >> 7) & 1
        elif c == 0x304: self.msie, self.mtie, self.meie = (v >> 3) & 1, (v >> 7) & 1, (v >> 11) & 1
        elif c == 0x305: self.mtvec = v & ~3
        elif c == 0x340: self.mscratch = v
        elif c == 0x341: self.mepc = v & ~1
        elif c == 0x342: self.mc_int, self.mc_code = v >> 31, v & 15
        # misa, mtval, mip: writes ignored

    def csr_op(self, f3, c, rd, src, src_is_x0):
        old = self.csr_read(c)
        wr = (f3 & 3) == 1 or not src_is_x0
        if wr and (c >> 10) == 3:
            raise Trap(2)
        op = f3 & 3
        new = src if op == 1 else (old | src) if op == 2 else (old & ~src)
        if wr:
            self.csr_write(c, new)
        self.wx(rd, old)

    # ---------------- traps ----------------
    def take(self, code, intr, epc):
        self.mc_int, self.mc_code = int(intr), code
        self.mpie, self.mie_b = self.mie_b, 0
        self.mepc = epc & ~1
        self.pc = self.mtvec & ~3

    def pending(self):
        e = (self.irq >> 2) & 1 & self.meie
        s = self.irq & 1 & self.msie
        t = (self.irq >> 1) & 1 & self.mtie
        return e, s, t

    # ---------------- one step ----------------
    def step(self, trace):
        e, s, t = self.pending()
        if self.mie_b and (e or s or t):
            self.take(11 if e else 3 if s else 7, True, self.pc)
            return
        pc = self.pc
        if trace is not None:
            trace.append(pc)
        try:
            lo = self.fetch16(pc)
            if lo & 3 == 3:
                ins = lo | (self.fetch16(pc + 2) << 16)
                self.pc = (pc + 4) & M32
                self.exec32(ins, pc)
            else:
                self.pc = (pc + 2) & M32
                self.exec16(lo, pc)
        except Trap as tr:
            self.take(tr.code, False, pc)

    def wait_wfi(self):
        e, s, t = self.pending()
        return not (e or s or t)

    # ---------------- 32-bit instructions ----------------
    def exec32(self, i, pc):
        op = i & 0x7F
        rd = (i >> 7) & 31
        f3 = (i >> 12) & 7
        r1 = (i >> 15) & 31
        r2 = (i >> 20) & 31
        f7 = i >> 25
        ii = sx(i >> 20, 12)
        si = sx(((i >> 25) << 5) | ((i >> 7) & 31), 12)
        bi = sx((((i >> 31) & 1) << 12) | (((i >> 7) & 1) << 11) | (((i >> 25) & 63) << 5) | (((i >> 8) & 15) << 1), 13)
        ui = i & 0xFFFFF000
        ji = sx((((i >> 31) & 1) << 20) | (((i >> 12) & 255) << 12) | (((i >> 20) & 1) << 11) | (((i >> 21) & 1023) << 1), 21)

        if op == 0x37:
            self.wx(rd, ui)
        elif op == 0x17:
            self.wx(rd, pc + ui)
        elif op == 0x6F:
            self.wx(rd, self.pc)
            self.pc = (pc + ji) & M32
        elif op == 0x67:
            if f3: raise Trap(2)
            t = (self.rx(r1) + ii) & M32 & ~1
            self.wx(rd, self.pc)
            self.pc = t
        elif op == 0x63:
            if f3 in (2, 3): raise Trap(2)
            a, b = self.rx(r1), self.rx(r2)
            sa, sb = sx(a, 32), sx(b, 32)
            c = {0: a == b, 1: a != b, 4: sa < sb, 5: sa >= sb, 6: a < b, 7: a >= b}[f3]
            if c:
                self.pc = (pc + bi) & M32
        elif op == 0x03:
            if f3 not in (0, 1, 2, 4, 5): raise Trap(2)
            self.rx(rd)  # register check before the access
            a = (self.rx(r1) + ii) & M32
            n = 1 << (f3 & 3)
            v = self.load(a, n)
            if f3 < 4:
                v = sx(v, 8 * n) & M32
            self.wx(rd, v)
        elif op == 0x23:
            if f3 > 2: raise Trap(2)
            a = (self.rx(r1) + si) & M32
            self.store(a, 1 << f3, self.rx(r2))
        elif op in (0x13, 0x33):
            imm_form = op == 0x13
            if imm_form:
                self.rx(rd)
                a, b = self.rx(r1), ii & M32
                if f3 in (1, 5):
                    if not (f7 == 0 or (f7 == 0x20 and f3 == 5)): raise Trap(2)
                    b = r2
            else:
                if not (f7 == 0 or (f7 == 0x20 and f3 in (0, 5))): raise Trap(2)
                self.rx(rd)
                a, b = self.rx(r1), self.rx(r2)
            sh = b & 31
            if f3 == 0:
                v = a - b if (not imm_form and f7 == 0x20) else a + b
            elif f3 == 1: v = a << sh
            elif f3 == 2: v = int(sx(a, 32) < sx(b, 32))
            elif f3 == 3: v = int(a < (b & M32))
            elif f3 == 4: v = a ^ b
            elif f3 == 5: v = (sx(a, 32) >> sh) if f7 == 0x20 else (a >> sh)
            elif f3 == 6: v = a | b
            else: v = a & b
            self.wx(rd, v)
        elif op == 0x0F:
            if f3 > 1: raise Trap(2)
        elif op == 0x73:
            if f3 == 0:
                if i == 0x00000073: raise Trap(11)
                if i == 0x00100073: raise Trap(3)
                if i == 0x30200073:
                    self.mie_b, self.mpie = self.mpie, 1
                    self.pc = self.mepc
                    return
                if i == 0x10500073:
                    self.wfi = True
                    return
                raise Trap(2)
            if f3 == 4: raise Trap(2)
            self.rx(rd)
            src = r1 if f3 & 4 else self.rx(r1)
            self.csr_op(f3, i >> 20, rd, src, r1 == 0)
        else:
            raise Trap(2)

    # ---------------- 16-bit instructions ----------------
    def exec16(self, c, pc):
        q = c & 3
        f = c >> 13
        b = lambda hi, lo: (c >> lo) & ((1 << (hi - lo + 1)) - 1)
        rp1 = 8 + b(9, 7)        # rd'/rs1'
        rp2 = 8 + b(4, 2)        # rd'/rs2'
        r = b(11, 7)
        r2 = b(6, 2)
        imm6 = sx((b(12, 12) << 5) | b(6, 2), 6)
        jimm = sx((b(12, 12) << 11) | (b(8, 8) << 10) | (b(10, 9) << 8) | (b(6, 6) << 7) |
                  (b(7, 7) << 6) | (b(2, 2) << 5) | (b(11, 11) << 4) | (b(5, 3) << 1), 12)
        bimm = sx((b(12, 12) << 8) | (b(6, 5) << 6) | (b(2, 2) << 5) | (b(11, 10) << 3) | (b(4, 3) << 1), 9)
        if q == 0:
            if f == 0:
                u = (b(10, 7) << 6) | (b(12, 11) << 4) | (b(5, 5) << 3) | (b(6, 6) << 2)
                if u == 0: raise Trap(2)
                self.wx(rp2, self.rx(2) + u)
            elif f == 2:
                u = (b(5, 5) << 6) | (b(12, 10) << 3) | (b(6, 6) << 2)
                self.wx(rp2, self.load((self.rx(rp1) + u) & M32, 4))
            elif f == 6:
                u = (b(5, 5) << 6) | (b(12, 10) << 3) | (b(6, 6) << 2)
                self.store((self.rx(rp1) + u) & M32, 4, self.rx(rp2))
            else:
                raise Trap(2)
        elif q == 1:
            if f == 0:
                self.wx(r, self.rx(r) + imm6)
            elif f == 1:
                self.wx(1, self.pc)
                self.pc = (pc + jimm) & M32
            elif f == 2:
                self.wx(r, imm6)
            elif f == 3:
                if r == 2:
                    n = sx((b(12, 12) << 9) | (b(4, 3) << 7) | (b(5, 5) << 6) | (b(2, 2) << 5) | (b(6, 6) << 4), 10)
                    if n == 0: raise Trap(2)
                    self.wx(2, self.rx(2) + n)
                else:
                    if imm6 == 0: raise Trap(2)
                    self.wx(r, (imm6 << 12) & M32)
            elif f == 4:
                k = b(11, 10)
                if k in (0, 1):
                    if b(12, 12): raise Trap(2)
                    a = self.rx(rp1)
                    self.wx(rp1, (a >> r2) if k == 0 else (sx(a, 32) >> r2))
                elif k == 2:
                    self.wx(rp1, self.rx(rp1) & imm6)
                else:
                    if b(12, 12): raise Trap(2)
                    a, d = self.rx(rp1), self.rx(rp2)
                    self.wx(rp1, [a - d, a ^ d, a | d, a & d][b(6, 5)])
            elif f == 5:
                self.pc = (pc + jimm) & M32
            elif f == 6:
                if self.rx(rp1) == 0: self.pc = (pc + bimm) & M32
            else:
                if self.rx(rp1) != 0: self.pc = (pc + bimm) & M32
        elif q == 2:
            if f == 0:
                if b(12, 12): raise Trap(2)
                self.wx(r, self.rx(r) << r2)
            elif f == 2:
                if r == 0: raise Trap(2)
                u = (b(3, 2) << 6) | (b(12, 12) << 5) | (b(6, 4) << 2)
                self.rx(r)
                self.wx(r, self.load((self.rx(2) + u) & M32, 4))
            elif f == 4:
                if not b(12, 12):
                    if r2 == 0:
                        if r == 0: raise Trap(2)
                        self.pc = self.rx(r) & ~1
                    else:
                        self.wx(r, self.rx(r2))
                else:
                    if r2 == 0:
                        if r == 0: raise Trap(3)
                        t = self.rx(r) & ~1
                        self.wx(1, self.pc)
                        self.pc = t
                    else:
                        self.wx(r, self.rx(r) + self.rx(r2))
            elif f == 6:
                u = (b(8, 7) << 6) | (b(12, 9) << 2)
                self.store((self.rx(2) + u) & M32, 4, self.rx(r2))
            else:
                raise Trap(2)
        else:
            raise Trap(2)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('bin')
    ap.add_argument('--trace')
    ap.add_argument('--sig', nargs=3, metavar=('BEGIN', 'END', 'FILE'))
    ap.add_argument('--regs')
    ap.add_argument('--max', type=int, default=2000000)
    a = ap.parse_args()
    cpu = Nudel(open(a.bin, 'rb').read())
    tr = [] if a.trace else None
    n = 0
    try:
        while n < a.max:
            if cpu.wfi:
                if cpu.wait_wfi():
                    print('nudel_iss: WFI with nothing to wake', file=sys.stderr)
                    sys.exit(2)
                cpu.wfi = False
            cpu.step(tr)
            n += 1
        print('nudel_iss: step limit', file=sys.stderr)
        sys.exit(2)
    except Halt:
        pass
    print('nudel_iss: %d instructions, %d failed checks' % (n, cpu.fails))
    if a.trace:
        with open(a.trace, 'w') as f:
            f.writelines('%08x\n' % p for p in tr)
    if a.sig:
        lo, hi = int(a.sig[0], 16), int(a.sig[1], 16)
        with open(a.sig[2], 'w') as f:
            for p in range(lo, hi, 4):
                f.write('%08x\n' % int.from_bytes(cpu.mem[p:p + 4], 'little'))
    if a.regs:
        with open(a.regs, 'w') as f:
            for r in range(1, 16):
                f.write('x%d %08x\n' % (r, cpu.x[r]))


if __name__ == '__main__':
    main()
