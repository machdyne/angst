#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
"""
Run Nudel test programs on the RTL (Icarus Verilog) and on the reference
model (tools/nudel_iss.py) and compare: PC of every fetched instruction,
the signature region and the final registers x1..x15. The architecture
tests also check every result against the value expected by the test
generator (RVMODEL_IO_ASSERT_GPR_EQ in sim/arch/model_test.h), so the
reference model itself is checked too.

Tests: the programs in sim/test (*.S; *.c with sim/crt0.S) and, if --arch points at a checkout of
github.com/riscv-non-isa/riscv-arch-test (tag 3.9.1), its rv32e_m tests
E, C and privilege.

Usage (from einfall/):
  python3 sim/run_tests.py [--w 1 2 4 8] [--arch DIR] [--only NAME] [--seed N]
                           [--cediv N]
"""
import argparse, glob, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
B = os.path.join(ROOT, 'build', 'sim')
CC = os.environ.get('RISCV_PREFIX', 'riscv64-unknown-elf-')
ARCH = ['-march=rv32ec_zicsr', '-mabi=ilp32e']
RTL = [os.path.join(ROOT, 'rtl', 'nudel', f) for f in
       ('nudel_regfile.v', 'nudel_rvc.v', 'nudel_core.v')]


def sh(cmd, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if r.returncode:
        sys.exit('command failed: %s\n%s%s' % (' '.join(cmd), r.stdout, r.stderr))
    return r.stdout


def build(src, name, extra):
    elf = os.path.join(B, name + '.elf')
    sh([CC + 'gcc'] + ARCH + ['-static', '-nostdlib', '-nostartfiles', '-DXLEN=32',
        '-DRVTEST_E=1', '-DTEST_CASE_1=True', '-DFLEN=0',
        '-I', os.path.join(HERE, 'arch'), '-T', os.path.join(HERE, 'arch', 'link.ld')]
       + extra + [src, '-o', elf])
    binf = os.path.join(B, name + '.bin')
    sh([CC + 'objcopy', '-O', 'binary', elf, binf])
    data = open(binf, 'rb').read()
    data += b'\0' * (-len(data) % 4)
    with open(os.path.join(B, name + '.hex'), 'w') as f:
        for i in range(0, len(data), 4):
            f.write('%08x\n' % int.from_bytes(data[i:i + 4], 'little'))
    syms = {}
    for line in sh([CC + 'nm', elf]).splitlines():
        p = line.split()
        if len(p) == 3:
            syms[p[2]] = p[0]
    return binf, syms


def vvp_for(w):
    out = os.path.join(B, 'tb_nudel_w%d.vvp' % w)
    sh(['iverilog', '-g2005', '-Wall', '-DNUDEL_SIM', '-Ptb_nudel.W=%d' % w, '-o', out]
       + RTL + [os.path.join(HERE, 'tb_nudel.v')])
    return out


def run(name, binf, syms, widths, seed, cediv=1):
    sig = []
    if 'begin_signature' in syms:
        sig = [syms['begin_signature'], syms['end_signature']]
    pre = os.path.join(B, name)
    iss = ['python3', os.path.join(ROOT, 'tools', 'nudel_iss.py'), binf,
           '--trace', pre + '.iss.trace', '--regs', pre + '.iss.regs']
    if sig:
        iss += ['--sig', sig[0], sig[1], pre + '.iss.sig']
    out = sh(iss)
    if not out.strip().endswith(' 0 failed checks'):
        print('FAIL %-28s reference model: %s' % (name, out.strip()))
        return False
    ok = True
    for w in widths:
        rtl = '%s.rtl%d.' % (pre, w)
        args = ['vvp', '-n', vvp_for.cache[w], '+HEX=' + pre + '.hex',
                '+TRACE=' + rtl + 'trace', '+REGS=' + rtl + 'regs',
                '+SEED=%d' % seed, '+CEDIV=%d' % cediv]
        if sig:
            args += ['+SIG=' + rtl + 'sig', '+SIG_BEGIN=' + sig[0], '+SIG_END=' + sig[1]]
        out = sh(args)
        if 'DONE' not in out:
            print('FAIL %-28s W=%d  %s' % (name, w, out.strip().splitlines()[-1:]))
            ok = False
            continue
        cyc = int(out.split('DONE:')[1].split()[0])
        if ' 0 failed checks' not in out:
            print('FAIL %-28s W=%d  %s' % (name, w, out.strip().splitlines()[-1]))
            ok = False
            continue
        for kind in (['trace', 'regs'] + (['sig'] if sig else [])):
            a = open(pre + '.iss.' + kind).read()
            b = open(rtl + kind).read()
            if a != b:
                la, lb = a.splitlines(), b.splitlines()
                n = next((i for i in range(min(len(la), len(lb))) if la[i] != lb[i]), min(len(la), len(lb)))
                print('FAIL %-28s W=%d  %s differs at line %d: iss %s rtl %s' % (
                    name, w, kind, n + 1, la[n] if n < len(la) else '-', lb[n] if n < len(lb) else '-'))
                ok = False
                break
        else:
            n_ins = open(pre + '.iss.trace').read().count('\n')
            print('ok   %-28s W=%d  %6d instr %8d cycles' % (name, w, n_ins, cyc))
    return ok


def run_dbg(widths):
    """Debug-port test: halt, register/PC access, single step, resume."""
    build(os.path.join(HERE, 'dbg.S'), 'dbg', [])
    ok = True
    for w in widths:
        out = os.path.join(B, 'tb_nudel_dbg_w%d.vvp' % w)
        sh(['iverilog', '-g2005', '-Wall', '-DNUDEL_SIM', '-DDEBUG_TEST',
            '-Ptb_nudel.W=%d' % w, '-o', out] + RTL + [os.path.join(HERE, 'tb_nudel.v')])
        r = sh(['vvp', '-n', out, '+HEX=' + os.path.join(B, 'dbg.hex')])
        good = 'PASS' in r
        print('%s %-28s W=%d' % ('ok  ' if good else 'FAIL', 'debug-port', w))
        if not good:
            print(r)
            ok = False
    return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--w', type=int, nargs='+', default=[1, 2, 4, 8])
    ap.add_argument('--arch')
    ap.add_argument('--only')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--cediv', type=int, default=1,
                    help='CPU clock enable every n cycles (clock divider)')
    a = ap.parse_args()
    os.makedirs(B, exist_ok=True)
    vvp_for.cache = {w: vvp_for(w) for w in a.w}

    tests = [(os.path.splitext(os.path.basename(s))[0], s, []) for s in
             sorted(glob.glob(os.path.join(HERE, 'test', '*.S')))]
    tests += [(os.path.splitext(os.path.basename(s))[0], s,
               ['-Os', os.path.join(HERE, 'crt0.S')]) for s in
              sorted(glob.glob(os.path.join(HERE, 'test', '*.c')))]
    if a.arch:
        suite = os.path.join(a.arch, 'riscv-test-suite')
        env = ['-I', os.path.join(suite, 'env')]
        for d in ('E', 'C', 'privilege'):
            # privilege tests install the framework's trap handler
            ex = env + (['-Drvtest_mtrap_routine=True'] if d == 'privilege' else [])
            for s in sorted(glob.glob(os.path.join(suite, 'rv32e_m', d, 'src', '*.S'))):
                tests.append(('%s-%s' % (d, os.path.splitext(os.path.basename(s))[0]), s, ex))
    if a.only:
        tests = [t for t in tests if a.only in t[0]]

    fails = 0 if (a.only or run_dbg(a.w)) else 1
    for name, src, extra in tests:
        binf, syms = build(src, name, extra)
        if not run(name, binf, syms, a.w, a.seed, a.cediv):
            fails += 1
    print('%s: %d tests, %d failed' % ('PASS' if not fails else 'FAIL', len(tests), fails))
    sys.exit(1 if fails else 0)


if __name__ == '__main__':
    main()
