#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
"""
einfall_image: build an Angst Einfall SPI-memory image.

  0x00  magic "LSAE"
  0x04  LENGTH  body length in bytes (little-endian)
  0x08  ENTRY   entry address
  0x0C  CRC     CRC-32 (IEEE 802.3) of the body
  0x10  ADDR, ~ADDR, TRIM, ~TRIM   configuration (outside the CRC)
  0x14  reserved for firmware (0xFF)
  0x20  body

Usage: einfall_image.py body.bin out.img [--entry 0x20000020]
                        [--addr 0x0C] [--trim 32] [--size N]
The output is padded to --size bytes (default: no padding) with 0xFF.
"""
import argparse, struct, zlib


def build(body, entry, addr=None, trim=None):
    hdr = b'LSAE' + struct.pack('<III', len(body), entry, zlib.crc32(body) & 0xFFFFFFFF)
    a = (addr, (~addr) & 0xFF) if addr is not None else (0xFF, 0xFF)
    t = (trim, (~trim) & 0xFF) if trim is not None else (0xFF, 0xFF)
    hdr += bytes([a[0], a[1], t[0], t[1]]) + b'\xff' * 12
    return hdr + body


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('body')
    ap.add_argument('out')
    ap.add_argument('--entry', type=lambda x: int(x, 0), default=0x20000020)
    ap.add_argument('--addr', type=lambda x: int(x, 0))
    ap.add_argument('--trim', type=lambda x: int(x, 0))
    ap.add_argument('--size', type=lambda x: int(x, 0), default=0)
    a = ap.parse_args()
    img = build(open(a.body, 'rb').read(), a.entry, a.addr, a.trim)
    if a.size:
        if len(img) > a.size:
            raise SystemExit('image larger than %d bytes' % a.size)
        img += b'\xff' * (a.size - len(img))
    open(a.out, 'wb').write(img)
    print('%s: %d bytes (body %d, CRC %08x)' % (a.out, len(img), len(img) - 32,
                                                zlib.crc32(img[32:32 + struct.unpack('<I', img[4:8])[0]])))


if __name__ == '__main__':
    main()
