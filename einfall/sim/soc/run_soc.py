#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
"""
Build the SoC test program and run the Einfall SoC tests (tb_soc.v):
boot from F-RAM (2- and 3-byte addresses), SRAM-only operation over I2C,
programming a blank F-RAM through the loader.

Usage (from einfall/): python3 sim/soc/run_soc.py [--w 1 4] [--only NAME]
"""
import argparse, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
B = os.path.join(ROOT, 'build', 'soc')
CC = os.environ.get('RISCV_PREFIX', 'riscv64-unknown-elf-')
SW = os.path.join(ROOT, 'sw')
RTL = sorted(os.path.join(ROOT, 'rtl', 'nudel', f) for f in os.listdir(os.path.join(ROOT, 'rtl', 'nudel'))) + \
      sorted(os.path.join(ROOT, 'rtl', 'soc', f) for f in os.listdir(os.path.join(ROOT, 'rtl', 'soc')))
ZR = os.path.join(os.path.dirname(ROOT), 'zufall', 'rtl')
RTL += [os.path.join(ZR, f) for f in (
    'prim/generic/zufall_sync.v', 'prim/generic/zufall_rst_sync.v', 'prim/sim/zufall_ro.v',
    'core/zufall_prescale.v', 'core/zufall_ero.v', 'core/zufall_health.v',
    'core/zufall_freqmon.v', 'core/zufall_clkmon.v', 'core/zufall_engine.v')]
TB = [os.path.join(HERE, 'spi_mem.v'), os.path.join(ROOT, 'fpga', 'einfall_spimem.v'), os.path.join(HERE, 'tb_soc.v')]


def sh(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode:
        sys.exit('command failed: %s\n%s%s' % (' '.join(cmd), r.stdout, r.stderr))
    return r.stdout


def build(name, ld, defs, src='fw_test.c'):
    elf = os.path.join(B, name + '.elf')
    sh([CC + 'gcc', '-march=rv32ec_zicsr', '-mabi=ilp32e', '-Os', '-nostdlib',
        '-nostartfiles', '-ffreestanding', '-I', SW, '-T', os.path.join(SW, ld)] + defs +
       [os.path.join(SW, 'crt0.S'), os.path.join(HERE, src), '-o', elf])
    binf = os.path.join(B, name + '.bin')
    sh([CC + 'objcopy', '-O', 'binary', elf, binf])
    return binf


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--w', type=int, nargs='+', default=[1, 4])
    ap.add_argument('--only')
    a = ap.parse_args()
    os.makedirs(B, exist_ok=True)

    # XIP images (bytes) and SRAM program (words)
    def image(name, defs, src='fw_test.c'):
        xb = build(name, 'link_xip.ld', defs, src)
        img = os.path.join(B, name + '.img')
        sh(['python3', os.path.join(ROOT, 'tools', 'einfall_image.py'), xb, img])
        data = open(img, 'rb').read()
        with open(os.path.join(B, name + '.hex'), 'w') as f:
            f.writelines('%02x\n' % b for b in data)
        return data
    data = image('fw_xip', [])
    for t in ('cd', 'i2cm', 'zuf'):
        image('fw_' + t, ['-DTEST_' + t.upper()], 'fw_periph.c')
    # Machdyne BASIC, if the BASIC repository is there (BASIC_DIR)
    bdir = os.environ.get('BASIC_DIR', os.path.join(os.path.dirname(os.path.dirname(ROOT)), 'basic'))
    have_basic = os.path.exists(os.path.join(bdir, 'basic.c'))
    if have_basic:
        sh(['make', '-s', '-C', os.path.join(SW, 'basic'), 'BASIC_DIR=' + os.path.abspath(bdir)])
        data_b = open(os.path.join(SW, 'basic', 'build', 'basic.img'), 'rb').read()
        with open(os.path.join(B, 'fw_basic.hex'), 'w') as f:
            f.writelines('%02x\n' % b for b in data_b)
        print('BASIC image %d bytes' % len(data_b))
    else:
        print('no BASIC repository at %s: skipping the BASIC test' % bdir)
    sb = build('fw_sram', 'link_sram.ld', ['-DSRAM_ONLY'])
    d = open(sb, 'rb').read()
    d += b'\0' * (-len(d) % 4)
    with open(os.path.join(B, 'fw_sram.hex'), 'w') as f:
        for i in range(0, len(d), 4):
            f.write('%08x\n' % int.from_bytes(d[i:i + 4], 'little'))
    print('image %d bytes, SRAM program %d bytes' % (len(data), len(d)))

    # name, ABYTES, MEM, CDMODE, ZUFALL, image
    runs = [('boot', 2, 1, 0, 0, 'fw_xip'), ('boot-3byte', 3, 1, 0, 0, 'fw_xip'),
            ('sram', 2, 0, 0, 0, 'fw_xip'), ('program', 2, 1, 0, 0, 'fw_xip'),
            ('cd', 2, 1, 0, 0, 'fw_cd'), ('i2cm', 2, 1, 1, 0, 'fw_i2cm'),
            ('zuf', 2, 1, 0, 1, 'fw_zuf')]
    if have_basic:
        runs.append(('basic', 2, 1, 0, 0, 'fw_basic'))
    # the gateware's block RAM F-RAM in place of the model
    runs.append(('boot-bram', 2, 1, 0, 0, 'fw_xip'))
    fails = 0
    for w in a.w:
        for name, ab, mem, cdm, zuf, fw in runs:
            if a.only and a.only not in name:
                continue
            vvp = os.path.join(B, 'tb_%s_w%d.vvp' % (name, w))
            sh(['iverilog', '-g2005', '-DEINFALL_SIM', '-DNUDEL_SIM', '-Ptb_soc.W=%d' % w,
                '-Ptb_soc.ABYTES=%d' % ab, '-Ptb_soc.MEM=%d' % mem,
                '-Ptb_soc.CDMODE=%d' % cdm, '-Ptb_soc.ZUFALL=%d' % zuf,
                '-Ptb_soc.MEMMODEL=%d' % (1 if name.endswith('bram') else 0), '-o', vvp] + RTL + TB)
            test = name.split('-')[0]
            out = sh(['vvp', '-n', vvp, '+TEST=' + test,
                      '+IMG=' + os.path.join(B, fw + '.hex'),
                      '+PRG=' + os.path.join(B, 'fw_sram.hex')])
            bad = [l for l in out.splitlines() if l.startswith('FAIL')]
            info = [l for l in out.splitlines() if l.startswith('info')]
            ok = not bad and ('PASS: ' + test) in out
            print('%s %-12s W=%d' % ('ok  ' if ok else 'FAIL', name, w))
            for l in (bad + info if not ok else info):
                print('       ' + l)
            if not ok:
                fails += 1
                with open(os.path.join(B, 'tb_%s_w%d.log' % (name, w)), 'w') as f:
                    f.write(out)
    print('PASS' if not fails else 'FAIL: %d runs failed' % fails)
    sys.exit(1 if fails else 0)


if __name__ == '__main__':
    main()
