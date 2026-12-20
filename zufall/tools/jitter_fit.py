#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
"""Thermal-jitter measurement and min-entropy bound from a CONFIG.LOW capture.

usage:
  jitter_fit.py low.bin [--n 64] [--target 0.9]   capture: one bit per byte
  jitter_fit.py --selftest                         synthetic data, known answer

Principle. In LOW mode Zufall samples RO1 every n RO2 periods (n = 64 << DIV).
In RO1 cycles the sampling phase advances by a nearly fixed amount D per
sample plus accumulated jitter, and each sample tells on which side of RO1's
duty-cycle boundary the phase lies. A window of W consecutive samples
therefore fixes the phase to about 1/W cycle (largest agreement between the
bits and a square wave of phase theta advancing by D). This gives a phase
reading e(w) every W samples, i.e. a time-error series of RO1 against RO2,
which is analysed with the standard frequency-stability method: the
Hadamard (second-difference) variance

    V(m) = < (e(w+2m) - 2 e(w+m) + e(w))^2 >,  tau = m W samples,
    V = 6 q + 2 a tau + beta tau^2,

where a tau is white frequency noise, the thermal jitter of the eRO model
(independent from period to period), beta tau^2 flicker frequency noise,
and q white phase noise (window resolution, resolver). Constant frequency
offset and linear drift cancel in the second difference. Bounded
deterministic jitter (supply ripple, coupling) does not grow with tau and
cannot fit as a. Only a is credited.

Bound. With the RO1 phase at the previous sample known exactly to an
adversary (worst case), a production bit that accumulates K = N / n samples
of thermal noise, Q = a K (RO1 cycles squared), satisfies

    |P(bit = 1 | past) - d| <= sum_m 2 |sin(pi m d)| / (pi m) exp(-2 pi^2 m^2 Q)

(eRO model of Baudet et al., J. Cryptology 24(2), 2011): the worst-case
bound -log2(max(d, 1 - d) + that sum). The credited figure is the average
conditional min-entropy -log2 E[max(P1, 1 - P1)] over the predicted phase,
which is what an extractor needs (it is never below the worst case and stays
useful when Q is small). Flicker, drift and deterministic jitter are treated
as known to the adversary.

Requires numpy.
"""
import argparse
import math
import sys

import numpy as np


def peak_freq(y):
    """Dominant frequency of the sample sequence (cycles per sample, 0..0.5)."""
    n = 1 << int(math.floor(math.log2(y.size)))
    p = np.abs(np.fft.rfft((y[:n] - y[:n].mean()) * np.hanning(n))) ** 2
    p[:4] = 0
    i = int(np.argmax(p))
    if 0 < i < p.size - 1:                       # parabolic refinement
        a, b, c = (np.log(p[j] + 1e-300) for j in (i - 1, i, i + 1))
        i = i + 0.5 * (a - c) / (a - 2 * b + c)
    return i / n


def local_D(bits, block=1 << 16):
    """D per block (follows slow frequency drift). D is only defined modulo 1
    and up to sign; the sign is fixed by the phase fit."""
    nb = max(1, bits.size // block)
    Ds = np.array([peak_freq(bits[i * block:(i + 1) * block].astype(float))
                   for i in range(nb)])
    return Ds, block


def window_phases(bits, W, D, d):
    """Phase theta (RO1 cycles) of each W-sample window, maximizing agreement.
    Bit j of a window agrees with phase theta when frac(theta + j D) lies in
    [0, d) for a 1 and in [d, 1) for a 0: an arc of theta per bit. The best
    theta is found by sweeping the arc endpoints."""
    nw = bits.size // W
    b = bits[: nw * W].reshape(nw, W).astype(np.int64)
    j = np.arange(W)
    Dw = D[:, None] if np.ndim(D) else D
    start = np.mod(-j * Dw, 1.0) * np.ones((nw, 1))          # theta where frac() = 0
    lo = np.where(b == 1, start, np.mod(start + d, 1.0))      # arc start
    ln = np.where(b == 1, d, 1 - d)                           # arc length
    hi = np.mod(lo + ln, 1.0)
    # count arcs covering theta = 0, then sweep +1 at lo, -1 at hi
    cover0 = (lo + ln > 1.0).sum(1) + (lo == 0).sum(1)
    pts = np.concatenate([lo, hi], 1)
    dlt = np.concatenate([np.ones_like(lo), -np.ones_like(hi)], 1)
    o = np.argsort(pts, 1, kind="stable")
    pts = np.take_along_axis(pts, o, 1)
    dlt = np.take_along_axis(dlt, o, 1)
    # at equal positions apply -1 before +1 (arcs are half-open)
    cnt = cover0[:, None] + np.cumsum(dlt, 1) - (lo == 0).sum(1)[:, None]
    k = np.argmax(cnt, 1)
    r = np.arange(nw)
    nxt = np.where(k + 1 < pts.shape[1], pts[r, np.minimum(k + 1, pts.shape[1] - 1)],
                   1.0 + pts[r, 0])
    theta = np.mod(0.5 * (pts[r, k] + nxt), 1.0)
    agree = cnt[r, k] / W
    return theta, agree


def phase_series(bits, W, n_d=None):
    d = bits.mean()
    Ds, block = local_D(bits)
    best = None
    for sgn in (1, -1):
        idx = np.minimum((np.arange(bits.size // W) * W) // block, Ds.size - 1)
        Dw = np.mod(sgn * Ds[idx], 1.0)
        theta, agree = window_phases(bits, W, Dw, d)
        if best is None or agree.mean() > best[2].mean():
            best = (theta, Dw, agree, sgn)
    theta, Dw, agree, sgn = best
    # time error: measured phase minus the phase predicted from D
    pred = np.concatenate([[0.0], np.cumsum(W * Dw[:-1])])
    e = np.unwrap(2 * math.pi * (theta - pred)) / (2 * math.pi)
    return e, agree, d, float(np.median(Dw))


def hadamard(e, mmax):
    m = np.unique(np.round(np.logspace(0, math.log10(mmax), 40)).astype(int))
    m = m[m * 2 < e.size // 4]
    v = np.array([np.mean((e[2 * k:] - 2 * e[k:-k] + e[:-2 * k]) ** 2) for k in m])
    cnt = np.array([e.size - 2 * k for k in m])
    return m, v, cnt


def fit_terms(tau, v, cnt):
    """Weighted least squares V = c0 + c1 tau + c2 tau^2 (all >= 0).
    Relative error of V(m) ~ sqrt(m / count) (overlapping estimator)."""
    w = 1.0 / (v * np.sqrt(np.maximum(tau / tau[0], 1) / cnt) + 1e-30)
    X = np.stack([np.ones_like(tau), tau, tau * tau], 1)
    best = None
    for keep in ((0, 1, 2), (0, 1), (1, 2), (1,)):        # non-negative subsets
        A = X[:, keep] * w[:, None]
        coef, *_ = np.linalg.lstsq(A, v * w, rcond=None)
        if np.all(coef >= 0):
            res = float(np.sum((A @ coef - v * w) ** 2))
            if best is None or res < best[0]:
                full = np.zeros(3)
                full[list(keep)] = coef
                best = (res, full)
    return best[1]


def measure_w(bits, W):
    e, agree, d, D = phase_series(bits, W)
    m, v, cnt = hadamard(e, e.size // 16)
    tau = m * W                                    # in samples
    c0, c1, c2 = fit_terms(tau.astype(float), v, cnt)
    return dict(W=W, d=d, D=D, agree=float(agree.mean()), a=c1 / 2, beta=c2,
                q=c0 / 6, tau=tau, V=v, e=e)


def measure(bits, W=None):
    """Thermal term a (RO1 cycles^2 per sample) and the other terms.
    The window must be long for phase resolution but short enough that the
    jitter accumulated inside it stays small (a W <= 0.005, about 0.07
    cycle rms); a window that is too long reads the jitter low, never high.
    Start at 128 samples and halve while the estimate says the window is too
    long."""
    if W:
        return measure_w(bits, W)
    r = None
    for Wc in (128, 64, 32, 16, 8, 4):
        if bits.size // Wc < 2000:
            continue
        rc = measure_w(bits, Wc)
        if rc["agree"] < 0.75:
            continue
        r = rc
        if rc["a"] * Wc <= 0.005:
            break
    if r is None:
        raise SystemExit("phase tracking failed (bit agreement below 75 % for every "
                         "window): not a LOW-mode capture?")
    return r


def hmin_worst(d, Q):
    """Worst-case bound (Baudet et al.): adversary's best guess for the
    least favourable previous phase."""
    s = sum(2 * abs(math.sin(math.pi * m * d)) / (math.pi * m) *
            math.exp(-2 * math.pi ** 2 * m * m * Q) for m in range(1, 50))
    return max(0.0, -math.log2(min(1.0, max(d, 1 - d) + s)))


_erf = np.frompyfunc(math.erf, 1, 1)


def hmin_avg(d, Q, grid=4096):
    """Average conditional min-entropy -log2 E_theta[max(P1, 1 - P1)], the
    adversary knowing the previous phase exactly and theta (the predicted
    phase, equidistributed by the rotation D) averaged. This is the quantity
    a seeded extractor needs (average min-entropy)."""
    if Q <= 0:
        return 0.0
    sig = math.sqrt(Q)
    th = (np.arange(grid) + 0.5) / grid
    p1 = np.zeros(grid)
    span = int(math.ceil(6 * sig)) + 1
    for j in range(-span, span + 1):   # wrapped Gaussian: P(frac(th + e) in [0, d))
        hi = (d - th + j) / (sig * math.sqrt(2))
        lo = (-th + j) / (sig * math.sqrt(2))
        p1 += 0.5 * (_erf(hi).astype(float) - _erf(lo).astype(float))
    return float(-math.log2(np.mean(np.maximum(p1, 1 - p1))))


def report(bits, n, target):
    r = measure(bits)
    a = r["a"]
    # uncertainty: halves of the capture
    h = [measure(x, r["W"])["a"] for x in (bits[: bits.size // 2], bits[bits.size // 2:])]
    print(f"{bits.size} samples, n = {n} RO2 periods per sample, duty d = {r['d']:.4f}")
    print(f"phase advance per sample D = {r['D']:.6f} RO1 cycles; window W = {r['W']} "
          f"samples, bit agreement {r['agree'] * 100:.2f} %")
    print("Hadamard variance of the RO1 time error [RO1 cycles^2]:")
    for t, v in list(zip(r["tau"], r["V"]))[:: max(1, len(r["tau"]) // 12)]:
        model = 6 * r["q"] + 2 * a * t + r["beta"] * t * t
        print(f"   tau {t:9d} samples   V {v:.3e}   fit {model:.3e}")
    print(f"terms: white phase q = {r['q']:.3e}, thermal (white FM) a = {a:.3e} per sample, "
          f"flicker FM beta = {r['beta']:.3e}")
    print(f"halves of the capture: a = {h[0]:.3e}, {h[1]:.3e}")
    a_cr = min([a] + h)
    print(f"credited thermal term (lowest of the three): a = {a_cr:.3e} per sample = "
          f"{math.sqrt(a_cr / n):.3e} RO1 cycles rms per RO2 period")
    print()
    d = r["d"]
    print("min-entropy per raw bit credited from thermal jitter alone:")
    print("   N (RO2 periods)   DIV   thermal Q     H avg (credited)   H worst case   "
          "bit/s at 70.85 MHz x H")
    for div in range(0, 4):
        N = 4096 << div
        Q = a_cr * N / n
        ha = hmin_avg(d, Q)
        print(f"   {N:15d}   {div:3d}   {Q:10.5f}    {ha:8.4f}           "
              f"{hmin_worst(d, Q):8.4f}       {70.85e6 / N * ha:8.0f}")
    need = next((dv for dv in range(4) if hmin_avg(d, a_cr * (4096 << dv) / n) >= target),
                None)
    print()
    if need is None:
        best = max(range(4), key=lambda dv: 70.85e6 / (4096 << dv) *
                   hmin_avg(d, a_cr * (4096 << dv) / n))
        print(f"H >= {target} per raw bit is not reached within CONFIG.DIV; the host "
              f"extractor takes the credited H as is (most entropy per second at DIV = {best})")
    else:
        print(f"H >= {target} per raw bit from DIV = {need} (N = {4096 << need})")
    return a_cr


def synth(rng, N, a, flick, drift, c=0.0, D=0.3731, d=0.48):
    """Synthetic LOW-mode samples: white FM (thermal, variance a per sample),
    flicker FM (sum of AR(1) frequency processes over 6 decades of time
    constants, scale 'flick'), linear frequency drift 'drift' (cycles per
    sample over the capture), white phase noise c (resolver)."""
    from scipy.signal import lfilter
    freq = np.full(N, D) + drift * np.linspace(-0.5, 0.5, N)
    if flick:
        for tau in np.logspace(1, 6, 6):
            phi = math.exp(-1 / tau)
            freq += lfilter([1.0], [1.0, -phi],
                            rng.normal(0, flick * math.sqrt(1 - phi * phi), N))
    phase = np.cumsum(freq + rng.normal(0, math.sqrt(a), N)) + rng.uniform()
    if c:
        phase += rng.normal(0, math.sqrt(c), N)
    return ((phase % 1.0) < d).astype(np.uint8)


def selftest():
    """Recover a known thermal term with flicker, drift and resolver noise
    present. Pass: within 25 %. Needs scipy (signal.lfilter) for the
    synthetic flicker noise."""
    rng = np.random.default_rng(1)
    N = 2_000_000
    cases = [  # thermal a, flicker scale, drift over capture, white phase c
        (2e-4, 0.0, 0.0, 0.0),
        (2e-5, 0.0, 1e-3, 0.0),
        (2e-5, 3e-5, 1e-3, 1e-5),
        (5e-6, 1e-5, 2e-3, 0.0),
        (1e-6, 3e-6, 1e-3, 0.0),
        (1e-5, 1e-4, 1e-3, 0.0),
    ]
    ok = True
    for a_true, fl, dr, c_true in cases:
        bits = synth(rng, N, a_true, fl, dr, c_true)
        r = measure(bits)
        err = r["a"] / a_true - 1
        print(f"true a {a_true:.0e} (flicker {fl:.0e}, drift {dr:.0e}, white phase "
              f"{c_true:.0e}): W {r['W']:3d}, agree {r['agree'] * 100:5.1f} %, "
              f"a {r['a']:.3e} ({err * 100:+.1f} %), beta {r['beta']:.2e}")
        if abs(err) > 0.25:
            ok = False
    print("selftest", "PASS" if ok else "FAIL")
    return ok


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("file", nargs="?")
    ap.add_argument("--n", type=int, default=64,
                    help="RO2 periods per sample of the capture (64 << DIV)")
    ap.add_argument("--target", type=float, default=0.9,
                    help="min-entropy target per raw bit for the N recommendation")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        sys.exit(0 if selftest() else 1)
    if not a.file:
        ap.error("capture file required")
    bits = np.fromfile(a.file, dtype=np.uint8)
    if bits.size == 0 or bits.max() > 1:
        sys.exit("expected one bit per byte (0/1)")
    report(bits, a.n, a.target)


if __name__ == "__main__":
    main()
