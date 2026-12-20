#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
"""Compute NIST SP 800-90B section 4.4 health-test cutoffs for a binary noise source.

usage: cutoffs.py H [log2_alpha] [W]
  H           claimed min-entropy per raw bit (0 < H <= 1)
  log2_alpha  false-positive probability exponent, alpha = 2^-log2_alpha (default 40)
  W           adaptive-proportion window for binary sources (default 1024)
"""
import math, sys
from fractions import Fraction

def rct_cutoff(H, a):
    # SP 800-90B 4.4.1: C = 1 + ceil(-log2(alpha) / H)
    return 1 + math.ceil(a / H)

def apt_cutoff(H, a, W):
    # SP 800-90B 4.4.2: C = 1 + CRITBINOM(W, 2^-H, 1 - alpha)
    # CRITBINOM: smallest k with P(X <= k) >= 1 - alpha, X ~ Bin(W-1... ) ; 90B uses Bin(W, p)
    p = 2.0 ** (-H)
    alpha = 2.0 ** (-a)
    # sum upper tail in log space for accuracy
    logs = [math.lgamma(W + 1) - math.lgamma(k + 1) - math.lgamma(W - k + 1)
            + k * math.log(p) + (W - k) * math.log1p(-p) for k in range(W + 1)]
    tail = 0.0
    # find smallest k with P(X > k) <= alpha
    for k in range(W, -1, -1):
        tail_gt_k = tail  # P(X > k)
        if tail_gt_k > alpha:
            return 1 + (k + 1)
        tail += math.exp(logs[k])
    return 1

if __name__ == "__main__":
    H = float(sys.argv[1]) if len(sys.argv) > 1 else 0.5
    a = int(sys.argv[2]) if len(sys.argv) > 2 else 40
    W = int(sys.argv[3]) if len(sys.argv) > 3 else 1024
    print(f"H={H} alpha=2^-{a} W={W}")
    print(f"RCT_CUTOFF={rct_cutoff(H, a)}")
    print(f"APT_CUTOFF={apt_cutoff(H, a, W)}")
