#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
"""Host tool for the Zufall capture firmware on a Machdyne Werkzeug.

Standard library only (Linux). Examples:

  zufall_capture.py info
  zufall_capture.py cap 1000000 -o raw.bin              # one bit per byte (0/1)
  zufall_capture.py cap 1000000 -o raw.bin --packed     # 8 bits per byte, MSB first
  zufall_capture.py restart 1000 1000 -o restart.bin    # needs CRESET wired
  zufall_capture.py low 2000000 -o low.bin              # jitter measurement
  zufall_capture.py read 2 | write 4 0x04 | clear

The default output (one bit per byte) is the input format of the NIST
SP 800-90B tools:  ea_non_iid -v raw.bin 1   and   ea_restart -v restart.bin 1
and of tools/jitter_fit.py (low.bin, with --n 64 << DIV).

'low' sets CONFIG.LOW (and DIV), captures the samples (FAULT is high in LOW
mode by design), then restores CONFIG = 0 and sends CLEAR.
"""
import argparse
import os
import select
import sys
import termios
import time
import tty


class Werkzeug:
    def __init__(self, dev):
        self.fd = os.open(dev, os.O_RDWR | os.O_NOCTTY)
        tty.setraw(self.fd)
        attr = termios.tcgetattr(self.fd)
        attr[3] &= ~termios.ECHO
        termios.tcsetattr(self.fd, termios.TCSANOW, attr)
        termios.tcflush(self.fd, termios.TCIOFLUSH)
        self.buf = b""

    def _fill(self, timeout):
        t_end = time.monotonic() + timeout
        while True:
            r, _, _ = select.select([self.fd], [], [], max(0.0, t_end - time.monotonic()))
            if r:
                d = os.read(self.fd, 65536)
                if d:
                    self.buf += d
                    return
            if time.monotonic() >= t_end:
                raise TimeoutError("no response from the Werkzeug")

    def read(self, n, timeout=10.0):
        while len(self.buf) < n:
            self._fill(timeout)
        d, self.buf = self.buf[:n], self.buf[n:]
        return d

    def readline(self, timeout=10.0):
        while b"\n" not in self.buf:
            self._fill(timeout)
        i = self.buf.index(b"\n")
        line, self.buf = self.buf[:i], self.buf[i + 1:]
        return line.decode(errors="replace")

    def cmd(self, s):
        os.write(self.fd, (s + "\n").encode())

    def text(self, s, timeout=10.0):
        self.cmd(s)
        return self.readline(timeout)

    def capture_run(self, progress=None):
        """Read frames until 'E'. Returns (packed bytes, end-line dict)."""
        data = bytearray()
        while True:
            t = self.read(1, timeout=15.0)
            if t == b"B":
                ln = self.read(2)
                n = ln[0] | (ln[1] << 8)
                data += self.read(n)
                if progress:
                    progress(len(data) * 8)
            elif t == b"E":
                end = dict(kv.split("=") for kv in self.readline().split())
                return bytes(data), {k: int(v) for k, v in end.items()}
            else:
                raise RuntimeError(f"protocol error: unexpected byte {t!r}")


def unpack(data, nbits):
    out = bytearray(nbits)
    for i in range(nbits):
        out[i] = (data[i >> 3] >> (7 - (i & 7))) & 1
    return bytes(out)


def write_bits(f, data, nbits, packed):
    if packed:
        f.write(data[: (nbits + 7) // 8])
    else:
        f.write(unpack(data, nbits))


def summary(bits):
    n = len(bits)
    ones = sum(bits)
    trans = sum(1 for i in range(1, n) if bits[i] != bits[i - 1])
    longest = run = 1
    for i in range(1, n):
        run = run + 1 if bits[i] == bits[i - 1] else 1
        longest = max(longest, run)
    return (f"{n} bits: ones {ones / n:.4f}, transitions {trans / max(1, n - 1):.4f}, "
            f"longest run {longest}")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-d", "--device", default="/dev/ttyACM0")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("info")
    sub.add_parser("clear")
    sub.add_parser("recover")
    p = sub.add_parser("read"); p.add_argument("reg")
    p = sub.add_parser("write"); p.add_argument("reg"); p.add_argument("val")
    p = sub.add_parser("cap")
    p.add_argument("bits", type=int)
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--packed", action="store_true")
    p = sub.add_parser("low")
    p.add_argument("bits", type=int)
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--div", type=int, default=0, choices=range(4))
    p = sub.add_parser("restart")
    p.add_argument("runs", type=int)
    p.add_argument("bits", type=int)
    p.add_argument("-o", "--output", required=True)
    p.add_argument("--packed", action="store_true")
    a = ap.parse_args()

    w = Werkzeug(a.device)

    if a.cmd in ("info", "clear", "recover"):
        print(w.text(a.cmd))
    elif a.cmd == "read":
        print(w.text(f"read {a.reg}"))
    elif a.cmd == "write":
        print(w.text(f"write {a.reg} {a.val}"))
    elif a.cmd == "cap":
        t0 = time.monotonic()

        def prog(n):
            rate = n / max(1e-6, time.monotonic() - t0)
            n = min(n, a.bits)
            print(f"\r{n}/{a.bits} bits, {rate:.0f} bit/s", end="", file=sys.stderr)

        w.cmd(f"cap {a.bits}")
        data, end = w.capture_run(prog)
        print(file=sys.stderr)
        n = end["bits"]
        with open(a.output, "wb") as f:
            write_bits(f, data, n, a.packed)
        print(f"{a.output}: {n} bits; faults {end['faults']}, overflow {end['overflow']}"
              + (", TIMEOUT (no bits: FAULT high?)" if end["timeout"] else ""))
        if n:
            print(summary(unpack(data, n)))
        if end["faults"] or end["overflow"] or end["timeout"]:
            sys.exit(1)
    elif a.cmd == "low":
        r = w.text(f"write 4 {(a.div << 2) | 1}")
        if not r.startswith("OK"):
            sys.exit(f"CONFIG write failed ({r}): is I2C connected?")
        time.sleep(0.05)
        t0 = time.monotonic()

        def prog(n):
            n = min(n, a.bits)
            rate = n / max(1e-6, time.monotonic() - t0)
            print(f"\r{n}/{a.bits} samples, {rate:.0f} /s", end="", file=sys.stderr)

        w.cmd(f"cap {a.bits}")
        data, end = w.capture_run(prog)
        print(file=sys.stderr)
        w.text("write 4 0")
        w.text("clear")
        n = end["bits"]
        with open(a.output, "wb") as f:
            write_bits(f, data, n, False)
        print(f"{a.output}: {n} LOW-mode samples, n = {64 << a.div} RO2 periods each; "
              f"overflow {end['overflow']}" + (", TIMEOUT" if end["timeout"] else ""))
        print(f"next: tools/jitter_fit.py {a.output} --n {64 << a.div}")
        if end["overflow"] or end["timeout"] or n != a.bits:
            sys.exit(1)
    elif a.cmd == "restart":
        w.cmd(f"restart {a.runs} {a.bits}")
        bad = 0
        with open(a.output, "wb") as f:
            for k in range(a.runs):
                data, end = w.capture_run()
                if end["bits"] != a.bits or end["faults"] or end["overflow"]:
                    bad += 1
                    print(f"\nrun {k}: {end}", file=sys.stderr)
                    if end["bits"] == 0 and k == 0:
                        print("no restart seen: is CRESET (Werkzeug pin 6) connected?",
                              file=sys.stderr)
                    continue
                write_bits(f, data, a.bits, a.packed)
                print(f"\r{k + 1}/{a.runs} restarts", end="", file=sys.stderr)
        print(file=sys.stderr)
        print(f"{a.output}: {a.runs - bad} runs x {a.bits} bits ({bad} failed)")
        if bad:
            sys.exit(1)


if __name__ == "__main__":
    main()
