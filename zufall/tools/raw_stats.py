#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
"""Quick statistics of a raw Zufall capture (one bit per byte, 0/1).

usage: raw_stats.py raw.bin

Bias and its stability, first-order Markov dependence, autocorrelation,
run lengths and an 8-bit pattern chi-square against an IID source with the
measured bias. A sanity check before the NIST SP 800-90B tools, which give
the entropy estimates (ea_iid / ea_non_iid).
"""
import math
import sys

import numpy as np


def main():
    b = np.fromfile(sys.argv[1], dtype=np.uint8)
    if b.size == 0 or b.max() > 1:
        sys.exit("expected one bit per byte (0/1)")
    n = b.size
    p1 = b.mean()
    print(f"{n} bits")
    print(f"P(1) = {p1:.5f}  (z = {(p1 - 0.5) / math.sqrt(0.25 / n):+.1f} against 0.5); "
          f"min-entropy of the bias alone {-math.log2(max(p1, 1 - p1)):.4f} bit")

    nb = n // 10000
    if nb >= 10:
        blk = b[: nb * 10000].reshape(nb, 10000).mean(1)
        print(f"P(1) over {nb} blocks of 10000: {blk.min():.4f} .. {blk.max():.4f}, "
              f"std {blk.std():.4f} (binomial {math.sqrt(p1 * (1 - p1) / 1e4):.4f})")

    a, c = b[:-1], b[1:]
    print(f"Markov: P(1|0) = {c[a == 0].mean():.5f}, P(1|1) = {c[a == 1].mean():.5f}")

    x = b.astype(np.float64) - p1
    var = np.dot(x, x)
    lags = list(range(1, 17)) + [32, 64, 128, 256, 512, 1024]
    zs = [np.dot(x[:-k], x[k:]) / var * math.sqrt(n) for k in lags]
    worst = max(range(len(lags)), key=lambda i: abs(zs[i]))
    print(f"autocorrelation, lags 1..16 and 32..1024: largest |z| = {abs(zs[worst]):.2f} "
          f"at lag {lags[worst]} ({len(lags)} lags)")

    edges = np.flatnonzero(np.diff(b)) + 1
    runs = np.diff(np.r_[0, edges, n])
    h = np.bincount(runs)
    print(f"runs: {runs.size}, longest {runs.max()}")
    print("  length  count  expected(IID, P(1) measured)")
    for L in range(1, min(13, h.size)):
        # runs alternate between 0 and 1; a run of value v has length L with
        # probability P(v)^(L-1) * (1 - P(v))
        e = sum(0.5 * q ** (L - 1) * (1 - q) for q in (p1, 1 - p1))
        print(f"  {L:6d} {h[L]:6d} {runs.size * e:9.1f}")

    w = b[: n // 8 * 8].reshape(-1, 8)
    v = (w * (1 << np.arange(7, -1, -1))).sum(1)
    cnt = np.bincount(v, minlength=256)
    k = np.array([bin(i).count("1") for i in range(256)])
    exp = v.size * p1 ** k * (1 - p1) ** (8 - k)
    chi = ((cnt - exp) ** 2 / exp).sum()
    print(f"8-bit patterns: chi-square {chi:.1f} (255 degrees of freedom, "
          f"99% range about 201..317)")


if __name__ == "__main__":
    main()
