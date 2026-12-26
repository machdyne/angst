#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Check the I/O option bits of an rf_pnr result against a pcf file: every
# pin with -pullup/-schmitt yes has the bit set, every other pin has it clear.
#   rf_check_io.py OUT_PREFIX PCF

import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "gen"))
sys.path.insert(0, HERE)
import arch as A  # noqa: E402
import json  # noqa: E402
from rf_pnr import read_pcf  # noqa: E402


def main():
    prefix, pcf = sys.argv[1], sys.argv[2]
    pj = json.load(open(prefix + ".pins.json"))
    a = A.by_name(pj["geometry"])
    words = {}
    for line in open(prefix + ".cfg.hex"):
        ad, v = line.split()
        words[int(ad, 16)] = int(v, 16)
    pins, opts = read_pcf(pcf)
    want = {}
    for pn, o in opts.items():
        want[pj["ports"][pn]["io"]] = o
    errors = 0
    for n, (x, y) in enumerate(a.io_order()):
        t = a.tiles[(x, y)]
        v = 0
        for k in range(A.WORDS_PER_TILE):
            v |= words.get(a.word_addr(x, y, k), 0) << (32 * k)
        for o in ("pullup", "schmitt"):
            f = t.fieldmap()[o]
            got = (v >> f.bit) & 1
            exp = want.get(n, {}).get(o, 0)
            if got != exp:
                errors += 1
                print("IO%d %s: %d, expected %d" % (n, o, got, exp))
    print("PASS I/O options %s" % os.path.basename(pcf) if not errors else "FAIL I/O options: %d errors" % errors)
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
