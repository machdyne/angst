#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# rasterfall_load: load an Angst Rasterfall image into emulation build A
# over UART, read every word back, check CFGCRC and enable the fabric.
#   rasterfall_load.py --port /dev/ttyUSB0 [--baud 115200] image.bin
#   rasterfall_load.py --port /dev/ttyUSB0 --id
#   rasterfall_load.py --port /dev/ttyUSB0 --disable

import argparse
import struct
import sys
import zlib

import time

import serial


class Bridge:
    def __init__(self, port, baud, verbose=False):
        self.s = serial.Serial(port, baud, timeout=2)
        self.drain(verbose)

    def drain(self, verbose=False, quiet=0.3, limit=5.0):
        """Skip whatever the port sends on its own when it is opened, e.g.
        the machboot supervisor's log ("[sv ...]" lines) that the Mozart and
        Sergei carriers' RP2040 replays to every new connection: wait until
        nothing has arrived for `quiet` seconds (at most `limit` seconds)."""
        got = b""
        t0 = last = time.monotonic()
        while time.monotonic() - last < quiet and time.monotonic() - t0 < limit:
            n = self.s.in_waiting
            if n:
                got += self.s.read(n)
                last = time.monotonic()
            else:
                time.sleep(0.02)
        if got:
            print("skipped %d bytes the serial port sent on its own%s" %
                  (len(got), ":" if verbose else " (--verbose shows them)"))
            if verbose:
                print(got.decode("ascii", "replace"))

    def _rx(self, n):
        d = self.s.read(n)
        if len(d) != n:
            raise IOError("timeout: got %d of %d bytes" % (len(d), n))
        return d

    def ident(self):
        self.s.write(b"I")
        return struct.unpack("<II", self._rx(8))

    def write(self, addr, data):
        self.s.write(b"W" + struct.pack("<HI", addr, data))
        if self._rx(1) != b"k":
            raise IOError("no ack")

    def burst(self, addr, words):
        self.s.write(b"B" + struct.pack("<HH", addr, len(words)) +
                     b"".join(struct.pack("<I", w) for w in words))
        if self._rx(1) != b"k":
            raise IOError("no ack")

    def pads(self):
        self.s.write(b"P")
        first = self._rx(1)
        if first == b"?":
            raise IOError("this gateware does not know 'P' (an older bitstream?)")
        return struct.unpack("<I", first + self._rx(3))[0]

    def dump(self, addr, count):
        self.s.write(b"D" + struct.pack("<HH", addr, count))
        return list(struct.unpack("<%dI" % count, self._rx(4 * count)))


def parse_image(img):
    if img[:4] != b"LSAR":
        raise ValueError("not a Rasterfall image")
    length, flags, crc = struct.unpack("<III", img[4:16])
    cfgcrc, geometry = struct.unpack("<II", img[20:28])
    body = img[32:32 + length]
    if zlib.crc32(body) & 0xFFFFFFFF != crc:
        raise ValueError("image CRC mismatch")
    recs, p = [], 0
    while True:
        h, = struct.unpack("<I", body[p:p + 4])
        p += 4
        count, addr = h >> 16, h & 0xFFFF
        if count == 0:
            break
        recs.append((addr, list(struct.unpack("<%dI" % count, body[p:p + 4 * count]))))
        p += 4 * count
    return geometry, cfgcrc, recs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", required=True)
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--id", action="store_true")
    ap.add_argument("--disable", action="store_true")
    ap.add_argument("--verbose", action="store_true")
    ap.add_argument("--watch", type=float, metavar="SECONDS",
                    help="after loading (or alone), print the fabric outputs every 0.1 s")
    ap.add_argument("image", nargs="?")
    a = ap.parse_args()
    b = Bridge(a.port, a.baud, a.verbose)
    ident, geom = b.ident()
    print("ID 0x%08X, GEOMETRY 0x%08X" % (ident, geom))
    if ident != 0x4C534152:
        sys.exit("not a Rasterfall fabric")
    if a.id:
        return
    if a.watch and not a.image:
        watch(b, a.watch)
        return
    b.write(0x7F02, 0)
    if a.disable:
        return
    geometry, cfgcrc, recs = parse_image(open(a.image, "rb").read())
    if geometry != geom:
        sys.exit("image is for geometry 0x%08X" % geometry)
    def ram(addr):
        # RAM contents (0x1000-0x11FF) need CONTROL.RAMCFG = 1
        return 0x1000 <= addr < 0x1200

    for addr, words in recs:
        if ram(addr):
            b.write(0x7F02, 4)
        b.burst(addr, words)
        if ram(addr):
            b.write(0x7F02, 0)
    readback = {}
    for addr, words in recs:
        if ram(addr):
            b.write(0x7F02, 4)
        got = b.dump(addr, len(words))
        if ram(addr):
            b.write(0x7F02, 0)
        for k, (w, g) in enumerate(zip(words, got)):
            if w != g:
                sys.exit("readback mismatch at 0x%04X: 0x%08X != 0x%08X" % (addr + k, g, w))
            readback[addr + k] = g
    cfg = b"".join(struct.pack("<I", readback.get(i, 0)) for i in range(4096))
    if zlib.crc32(cfg) & 0xFFFFFFFF != cfgcrc:
        sys.exit("CFGCRC mismatch")
    b.write(0x7F02, 1)
    print("loaded %d words, readback and CFGCRC OK, fabric enabled" %
          sum(len(w) for _, w in recs))
    if a.watch:
        watch(b, a.watch)


def watch(b, seconds):
    """Print the fabric outputs ('P'): IO7 .. IO0, then IO15 .. IO8 etc."""
    t0 = time.monotonic()
    while time.monotonic() - t0 < seconds:
        v = b.pads()
        print("%6.2f s  IO31..0 %s %s %s %s  (0x%08X)" % (
            time.monotonic() - t0, *(format((v >> s) & 0xFF, "08b") for s in (24, 16, 8, 0)), v))
        time.sleep(0.1)


if __name__ == "__main__":
    main()
