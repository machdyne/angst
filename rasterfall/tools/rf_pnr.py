#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# rf_pnr: pack, place and route a Yosys JSON netlist (synth_rasterfall.ys)
# onto an Angst Rasterfall fabric and write the configuration image.
#
#   rf_pnr.py --geom full --json design.json --top top [--pcf pins.pcf]
#             --out build/design   [--seed N]
# writes OUT.bin (image), OUT.cfg.hex (word writes for test benches),
# OUT.pins.json (port -> I/O number), OUT.bits.v (baked configuration) and
# OUT.rpt (report).

import argparse
import heapq
import json
import math
import os
import random
import struct
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "gen"))
import arch as A  # noqa: E402


class PnrError(Exception):
    pass


# ---------------------------------------------------------------- netlist

def parse_bits(s):
    """Yosys JSON parameter (binary string, MSB first) -> int."""
    if isinstance(s, int):
        return s
    s = s.replace("x", "0").replace("z", "0")
    return int(s, 2) if s else 0


class Netlist:
    def __init__(self, path, top):
        j = json.load(open(path))
        m = j["modules"][top]
        self.ports = {}    # name -> (dir, [bits])
        for name, p in m["ports"].items():
            self.ports[name] = (p["direction"], p["bits"])
        self.cells = {}
        for name, c in m["cells"].items():
            self.cells[name] = c
        self.init = {}     # bit -> 0/1
        self.netnames = {}
        for name, n in m["netnames"].items():
            if not name.startswith("$"):
                for k, b in enumerate(n["bits"]):
                    if isinstance(b, int):
                        nn = name if len(n["bits"]) == 1 else "%s[%d]" % (name, k)
                        if b not in self.netnames or len(nn) < len(self.netnames[b]):
                            self.netnames[b] = nn
            iv = n.get("attributes", {}).get("init")
            if iv is None:
                continue
            iv = iv if isinstance(iv, str) else format(iv, "0%db" % len(n["bits"]))
            for k, b in enumerate(n["bits"]):
                ch = iv[len(iv) - 1 - k] if k < len(iv) else "x"
                if ch in "01" and isinstance(b, int):
                    self.init[b] = int(ch)

    def port_bits(self):
        """(port bit name, dir, net)"""
        out = []
        for name, (d, bits) in self.ports.items():
            for k, b in enumerate(bits):
                pn = name if len(bits) == 1 else "%s[%d]" % (name, k)
                out.append((pn, d, b))
        return out


def const_net(n):
    return n in ("0", "1", "x", "z")


def const_val(n):
    return 1 if n == "1" else 0


# ---------------------------------------------------------------- packing

class LC:
    def __init__(self, name):
        self.name = name
        self.init = 0          # 16-bit, logical inputs
        self.ins = []          # logical input nets
        self.out = None
        self.ff = None         # dict or None
        self.slot = None       # (x, y, i)

    def key(self):
        if not self.ff:
            return None
        f = self.ff
        return (f["clk"], f["clk_inv"], f["ce"], f["sr"])


def fold_lut(init, ins):
    """Remove constant and duplicate inputs from a LUT4 function."""
    ins = list(ins) + [None] * (4 - len(ins))
    changed = True
    while changed:
        changed = False
        for k, n in enumerate(ins):
            if n is None:
                continue
            if const_net(n):
                v = const_val(n)
                new = 0
                for p in range(16):
                    q = (p & ~(1 << k)) | (v << k)
                    if (init >> q) & 1:
                        new |= 1 << p
                init, ins[k] = new, None
                changed = True
                break
            for k2 in range(k + 1, 4):
                if ins[k2] == n:
                    new = 0
                    for p in range(16):
                        q = (p & ~(1 << k2)) | (((p >> k) & 1) << k2)
                        if (init >> q) & 1:
                            new |= 1 << p
                    init, ins[k2] = new, None
                    changed = True
                    break
            if changed:
                break
    # make the function independent of unused inputs (they read 0)
    for k in range(4):
        if ins[k] is None:
            new = 0
            for p in range(16):
                q = p & ~(1 << k)
                if (init >> q) & 1:
                    new |= 1 << p
            init = new
    return init, ins


def pack(nl):
    drivers, users = {}, {}
    for pn, d, b in nl.port_bits():
        if d == "input":
            drivers[b] = ("port", pn)
        else:
            users.setdefault(b, []).append(("port", pn))
    for cn, c in nl.cells.items():
        if c["type"] not in ("RF_LUT4", "RF_FF"):
            raise PnrError("unsupported cell %s (%s)" % (cn, c["type"]))
        outpin = "O" if c["type"] == "RF_LUT4" else "Q"
        for pin, bits in c["connections"].items():
            b = bits[0]
            if pin == outpin:
                drivers[b] = (cn, pin)
            else:
                users.setdefault(b, []).append((cn, pin))
    lcs = []
    used_luts = set()
    for cn, c in sorted(nl.cells.items()):
        if c["type"] != "RF_FF":
            continue
        p = c["parameters"]
        conn = {k: v[0] for k, v in c["connections"].items()}
        has_sr = parse_bits(p.get("HAS_SR", "0"))
        srval = parse_bits(p.get("SR_VALUE", "0"))
        q = conn["Q"]
        iv = nl.init.get(q)
        if has_sr:
            if iv is not None and iv != srval:
                raise PnrError("%s: start value %d differs from set/reset value %d" % (cn, iv, srval))
        elif iv is not None:
            srval = iv
        clk = conn["CLK"]
        if const_net(clk):
            raise PnrError("%s: constant clock" % cn)
        ff = {"clk": clk, "clk_inv": parse_bits(p.get("CLK_INV", "0")),
              "ce": conn["CE"] if not const_net(conn["CE"]) else ("1" if conn["CE"] == "1" else "0"),
              "sr": conn["SR"] if has_sr and not const_net(conn["SR"]) else None,
              "srasync": parse_bits(p.get("SR_ASYNC", "0")) if has_sr else 0,
              "srval": srval}
        if has_sr and conn["SR"] == "1":
            raise PnrError("%s: SR tied high" % cn)
        lc = LC(cn)
        lc.ff = ff
        lc.out = q
        d = conn["D"]
        drv = drivers.get(d)
        if drv and drv[0] != "port" and nl.cells[drv[0]]["type"] == "RF_LUT4" \
                and len(users.get(d, [])) == 1 and drv[0] not in used_luts:
            lut = nl.cells[drv[0]]
            lconn = {k: v[0] for k, v in lut["connections"].items()}
            lc.init, lc.ins = fold_lut(parse_bits(lut["parameters"]["INIT"]),
                                       [lconn[k] for k in ("I0", "I1", "I2", "I3")])
            used_luts.add(drv[0])
        elif const_net(d):
            lc.init, lc.ins = (0xFFFF if d == "1" else 0), [None] * 4
        else:
            lc.init, lc.ins = fold_lut(0xAAAA, [d])
        lcs.append(lc)
    for cn, c in sorted(nl.cells.items()):
        if c["type"] != "RF_LUT4" or cn in used_luts:
            continue
        conn = {k: v[0] for k, v in c["connections"].items()}
        lc = LC(cn)
        lc.init, lc.ins = fold_lut(parse_bits(c["parameters"]["INIT"]),
                                   [conn[k] for k in ("I0", "I1", "I2", "I3")])
        lc.out = conn["O"]
        lcs.append(lc)
    return lcs, drivers, users


# ---------------------------------------------------------------- placement

def read_pcf(path):
    pins = {}
    if not path:
        return pins
    for line in open(path):
        line = line.split("#")[0].strip()
        if not line:
            continue
        f = line.split()
        if f[0] != "set_io" or len(f) != 3:
            raise PnrError("bad pcf line: %s" % line)
        n = f[2].upper()
        pins[f[1]] = int(n[2:]) if n.startswith("IO") else int(n)
    return pins


class Design:
    def __init__(self, a, nl, pcf, seed):
        self.a, self.nl = a, nl
        self.rng = random.Random(seed)
        self.lcs, self.drivers, self.users = pack(nl)
        self.lc_by_out = {lc.out: lc for lc in self.lcs}
        self.ios = a.io_order()
        self.g0, self.g1 = a.gclk_pins()
        self.assign_io(read_pcf(pcf))

    def assign_io(self, pcf):
        pb = self.nl.port_bits()
        clocks = sorted({lc.ff["clk"] for lc in self.lcs if lc.ff})
        if len(clocks) > 2:
            raise PnrError("more than 2 clocks")
        self.clocks = {}
        self.port_io = {}
        used = set()
        for pn, d, b in pb:
            if pn in pcf:
                n = pcf[pn]
                if n in used or not 0 <= n < len(self.ios):
                    raise PnrError("bad or duplicate I/O for %s" % pn)
                self.port_io[pn] = n
                used.add(n)
        for c in clocks:
            src = self.drivers.get(c)
            if not src or src[0] != "port":
                raise PnrError("clock net is not driven by an input port")
            pn = src[1]
            if pn not in self.port_io:
                for g in (self.g0, self.g1):
                    if g not in used:
                        self.port_io[pn] = g
                        used.add(g)
                        break
            n = self.port_io.get(pn)
            if n == self.g0:
                self.clocks[c] = 0
            elif n == self.g1:
                self.clocks[c] = 1
            else:
                raise PnrError("clock %s must be on IO%d or IO%d" % (pn, self.g0, self.g1))
        free = [n for n in range(len(self.ios)) if n not in used and n not in (self.g0, self.g1)]
        free += [n for n in (self.g0, self.g1) if n not in used]
        for pn, d, b in pb:
            if pn not in self.port_io:
                if not free:
                    raise PnrError("out of I/O")
                self.port_io[pn] = free.pop(0)
        self.port_net = {pn: (d, b) for pn, d, b in pb}

    # ------------------------------------------------------------ place
    def slots(self):
        return [(x, y, i) for (x, y), t in sorted(self.a.tiles.items()) if t.kind == "logic"
                for i in range(A.LCS)]

    def place(self):
        a = self.a
        slots = self.slots()
        if len(self.lcs) > len(slots):
            raise PnrError("design needs %d logic cells, fabric has %d" % (len(self.lcs), len(slots)))
        self.occ = {}            # slot -> lc
        self.tile_keys = {}      # (x,y) -> {key: count}

        def fits(lc, xy):
            k = lc.key()
            if k is None:
                return True
            ks = self.tile_keys.get(xy, {})
            return all(kk == k for kk, c in ks.items() if c > 0)

        def put(lc, s):
            lc.slot = s
            self.occ[s] = lc
            k = lc.key()
            if k is not None:
                d = self.tile_keys.setdefault(s[:2], {})
                d[k] = d.get(k, 0) + 1

        def take(lc):
            s = lc.slot
            del self.occ[s]
            k = lc.key()
            if k is not None:
                self.tile_keys[s[:2]][k] -= 1
            lc.slot = None

        self.put, self.take, self.fits = put, take, fits
        order = sorted(self.lcs, key=lambda lc: (lc.key() is None, str(lc.key())))
        for lc in order:
            for s in slots:
                if s not in self.occ and fits(lc, s[:2]):
                    put(lc, s)
                    break
            else:
                raise PnrError("no legal slot for %s (control sets)" % lc.name)
        # nets: terminals are LCs or fixed I/O positions
        self.nets = {}
        for lc in self.lcs:
            self.nets.setdefault(lc.out, set()).add(("lc", lc))
            nets_in = list(lc.ins)
            if lc.ff:
                nets_in += [lc.ff["ce"], lc.ff["sr"]]
            for n in nets_in:
                if n in self.clocks:
                    raise PnrError("clock net used as data or control (%s)" % lc.name)
                if n is not None and not const_net(n):
                    self.nets.setdefault(n, set()).add(("lc", lc))
        for pn, (d, b) in self.port_net.items():
            if const_net(b) or b in self.clocks and d == "input" and \
                    all(u[0] != "port" and self.nl.cells[u[0]]["type"] == "RF_FF" and u[1] == "CLK"
                        for u in self.users.get(b, [])):
                continue
            self.nets.setdefault(b, set()).add(("io", self.ios[self.port_io[pn]]))
        self.nets = {n: list(t) for n, t in self.nets.items() if len(t) > 1}
        self.lc_nets = {}
        for n, terms in self.nets.items():
            for kind, v in terms:
                if kind == "lc":
                    self.lc_nets.setdefault(v.name, []).append(n)

        def pos(term):
            kind, v = term
            return v.slot[:2] if kind == "lc" else v

        def hpwl(n):
            xs, ys = zip(*(pos(t) for t in self.nets[n]))
            return (max(xs) - min(xs)) + (max(ys) - min(ys))

        cost = {n: hpwl(n) for n in self.nets}
        total = sum(cost.values())
        movable = list(self.lcs)
        if not movable or not self.nets:
            return
        T = 2.0
        iters = max(100, int(8 * len(movable) ** 1.33))
        while T > 0.005:
            accepted = 0
            for _ in range(iters):
                lc = self.rng.choice(movable)
                s = self.rng.choice(slots)
                if s == lc.slot:
                    continue
                other = self.occ.get(s)
                s0 = lc.slot
                take(lc)
                if other:
                    take(other)
                ok = fits(lc, s[:2])
                if ok:
                    put(lc, s)
                    if other:
                        ok = fits(other, s0[:2])
                        if ok:
                            put(other, s0)
                        else:
                            take(lc)
                if not ok:
                    put(lc, s0)
                    if other and other.slot is None:
                        put(other, s)
                    continue
                touched = set(self.lc_nets.get(lc.name, []))
                if other:
                    touched |= set(self.lc_nets.get(other.name, []))
                delta = 0
                newc = {}
                for n in touched:
                    newc[n] = hpwl(n)
                    delta += newc[n] - cost[n]
                if delta <= 0 or self.rng.random() < math.exp(-delta / T):
                    cost.update(newc)
                    total += delta
                    accepted += 1
                else:
                    take(lc)
                    if other:
                        take(other)
                    put(lc, s0)
                    if other:
                        put(other, s)
            T *= 0.9 if accepted > iters * 0.1 else 0.8
        self.wirelength = total

    # ------------------------------------------------------------ route
    def build_graph(self):
        self.edges = {}     # src node -> list of (dst, tile, mux, sel)
        for t in self.a.tiles.values():
            for m in t.muxes:
                for sel, s in enumerate(m.srcs):
                    if s in (A.C0, A.C1, A.NC, "gclk0", "gclk1"):
                        continue
                    self.edges.setdefault(s, []).append((m.dst, t, m, sel))

    def route(self, max_iter=60):
        a = self.a
        n = A.node
        self.build_graph()
        # sinks per net
        jobs = {}
        for net, terms in self.nets.items():
            src = None
            sinks = []
            d = self.drivers.get(net)
            for kind, v in terms:
                if kind == "lc":
                    lc = v
                    x, y, i = lc.slot
                    if lc.out == net:
                        src = n(x, y, "o%d" % i)
                    if net in lc.ins:
                        sinks.append(("lcin", lc, frozenset(n(x, y, "lc%d_i%d" % (i, j)) for j in range(4))))
                    if lc.ff and net in (lc.ff["ce"], lc.ff["sr"]):
                        for p in ("ce", "sr"):
                            if lc.ff[p] == net:
                                sinks.append(("ctl", (x, y, p), frozenset([n(x, y, p)])))
                else:
                    x, y = v
                    if d and d[0] == "port" and self.ios[self.port_io[d[1]]] == (x, y):
                        src = n(x, y, "i")
                    else:
                        sinks.append(("io", (x, y), frozenset([n(x, y, "o")])))
            if src is None:
                raise PnrError("net %s has no source" % net)
            # one sink per tile control pin
            seen, uniq = set(), []
            for s in sinks:
                k = (s[0], s[1] if s[0] != "lcin" else s[1].name)
                if k not in seen:
                    seen.add(k)
                    uniq.append(s)
            jobs[net] = (src, uniq)
        self.jobs = jobs
        hist = {}
        pres = 0.5
        occ = {}
        trees = {}

        def node_cost(v, net_tree):
            if v in net_tree:
                return 0.0
            o = occ.get(v, 0)
            return (1.0 + hist.get(v, 0.0)) * (1.0 + pres * o)

        for it in range(max_iter):
            for net in sorted(jobs, key=lambda k: -len(jobs[k][1])):
                if net in trees:
                    for v in trees[net][0]:
                        occ[v] -= 1
                src, sinks = jobs[net]
                tree = {src: None}     # node -> (parent, tile, mux, sel)
                pins = {}
                for kind, key, targets in sinks:
                    targets = set(targets)
                    dist = {v: 0.0 for v in tree}
                    pq = [(0.0, v) for v in tree]
                    heapq.heapify(pq)
                    prev = {}
                    found = None
                    while pq:
                        dv, v = heapq.heappop(pq)
                        if dv > dist.get(v, 1e18):
                            continue
                        if v in targets and v not in tree:
                            found = v
                            break
                        for (w, t, m, sel) in self.edges.get(v, ()):
                            if a.nodes[w] == "pin" and w not in targets:
                                continue
                            nd = dv + node_cost(w, tree)
                            if nd < dist.get(w, 1e18):
                                dist[w] = nd
                                prev[w] = (v, t, m, sel)
                                heapq.heappush(pq, (nd, w))
                    if found is None:
                        raise PnrError("net %s: unroutable sink %s" % (net, kind))
                    v = found
                    while v not in tree:
                        tree[v] = prev[v]
                        v = prev[v][0]
                    if kind == "lcin":
                        pins[key.name] = found
                for v in tree:
                    occ[v] = occ.get(v, 0) + 1
                trees[net] = (tree, pins)
            over = [v for v, c in occ.items() if c > 1]
            for v in over:
                hist[v] = hist.get(v, 0.0) + 0.5 * (occ[v] - 1)
            self.route_iters = it + 1
            if not over:
                break
            pres *= 1.6
        else:
            raise PnrError("routing did not converge (%d overused nodes)" % len(over))
        self.trees = trees

    # ------------------------------------------------------------ bits
    def bitstream(self):
        a = self.a
        n = A.node
        bits = {xy: 0 for xy in a.tiles}

        def setf(t, name, val):
            f = t.fieldmap()[name]
            assert 0 <= val < (1 << f.width)
            bits[(t.x, t.y)] |= val << f.bit

        def setmux(t, m, sel):
            cur = (bits[(t.x, t.y)] >> m.bit) & ((1 << m.width) - 1)
            if cur and cur != sel:
                raise PnrError("mux %s/%s set twice" % (t.name, m.name))
            bits[(t.x, t.y)] |= sel << m.bit

        muxof = {}
        for t in a.tiles.values():
            for m in t.muxes:
                muxof[m.dst] = (t, m)
        # routing
        for net, (tree, pins) in self.trees.items():
            for v, p in tree.items():
                if p is None:
                    continue
                _, t, m, sel = p
                setmux(t, m, sel)
        # logic cells
        for lc in self.lcs:
            x, y, i = lc.slot
            t = a.tiles[(x, y)]
            pins = self.trees.get(lc.out, (None, {}))  # unused
            perm = {}
            for k, net in enumerate(lc.ins):
                if net is None:
                    continue
                pinnode = self.trees[net][1][lc.name]
                perm[k] = int(pinnode.rsplit("_i", 1)[1])
            init = 0
            for p in range(16):
                lidx = 0
                for k, j in perm.items():
                    lidx |= ((p >> j) & 1) << k
                if (lc.init >> lidx) & 1:
                    init |= 1 << p
            setf(t, "lc%d_init" % i, init)
            if lc.ff:
                f = lc.ff
                setf(t, "lc%d_ffen" % i, 1)
                setf(t, "lc%d_srval" % i, f["srval"])
                setf(t, "lc%d_srasync" % i, f["srasync"])
                g = self.clocks[f["clk"]]
                cur_sel = (bits[(x, y)] >> t.fieldmap()["clk_sel"].bit) & 1
                cur_inv = (bits[(x, y)] >> t.fieldmap()["clk_inv"].bit) & 1
                if (cur_sel, cur_inv) not in ((0, 0), (g, f["clk_inv"])):
                    raise PnrError("clock conflict in %s" % t.name)
                setf(t, "clk_sel", g) if not cur_sel else None
                setf(t, "clk_inv", f["clk_inv"]) if not cur_inv else None
                if f["ce"] == "1":
                    tc, mc = muxof[n(x, y, "ce")]
                    setmux(tc, mc, mc.srcs.index(A.C1))
                elif f["ce"] == "0":
                    pass
        # I/O
        gt = a.tiles[(0, 0)]
        for net, g in self.clocks.items():
            setf(gt, "gclk%d_src" % g, 1)
        for pn, (d, b) in self.port_net.items():
            x, y = self.ios[self.port_io[pn]]
            t = a.tiles[(x, y)]
            if d == "input":
                if b in self.nets:
                    setf(t, "ie", 1)
            else:
                to, mo = muxof[n(x, y, "o")]
                if const_net(b):
                    setmux(to, mo, mo.srcs.index(A.C1) if b == "1" else 0)
                toe, moe = muxof[n(x, y, "oe")]
                setmux(toe, moe, moe.srcs.index(A.C1))
        self.bits = bits
        return bits

    def words(self):
        w = {}
        for (x, y), v in self.bits.items():
            for k in range(A.WORDS_PER_TILE):
                w[self.a.word_addr(x, y, k)] = (v >> (32 * k)) & 0xFFFFFFFF
        return w


# ---------------------------------------------------------------- image

def make_image(a, words, flags=0):
    body = b""
    for (x, y) in sorted(a.tiles):
        base = a.word_addr(x, y, 0)
        body += struct.pack("<I", (A.WORDS_PER_TILE << 16) | base)
        for k in range(A.WORDS_PER_TILE):
            body += struct.pack("<I", words.get(base + k, 0))
    body += struct.pack("<I", 0)
    cfg = b"".join(struct.pack("<I", words.get(i, 0)) for i in range(4096))
    hdr = b"LSAR" + struct.pack("<III", len(body), flags, zlib.crc32(body) & 0xFFFFFFFF)
    hdr += bytes([0xFF, 0x00, 0xFF, 0x00])
    hdr += struct.pack("<II", zlib.crc32(cfg) & 0xFFFFFFFF, a.geometry_word())
    hdr += struct.pack("<I", 0)
    return hdr + body


def nl_names(nl):
    """Readable name of each net bit (shortest public net name)."""
    j = None
    names = {}
    for pn, d, b in nl.port_bits():
        names[pn] = b
    return names


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--geom", default="full")
    ap.add_argument("--json", required=True)
    ap.add_argument("--top", required=True)
    ap.add_argument("--pcf")
    ap.add_argument("--out", required=True)
    ap.add_argument("--seed", type=int, default=1)
    args = ap.parse_args()
    a = A.by_name(args.geom)
    try:
        nl = Netlist(args.json, args.top)
        d = Design(a, nl, args.pcf, args.seed)
        d.place()
        d.route()
        d.bitstream()
    except PnrError as e:
        print("rf_pnr: error: %s" % e, file=sys.stderr)
        sys.exit(1)
    words = d.words()
    img = make_image(a, words)
    with open(args.out + ".bin", "wb") as f:
        f.write(img)
    with open(args.out + ".cfg.hex", "w") as f:
        for (x, y) in sorted(a.tiles):
            for k in range(A.WORDS_PER_TILE):
                ad = a.word_addr(x, y, k)
                f.write("%04x %08x\n" % (ad, words.get(ad, 0)))
    with open(args.out + ".pins.json", "w") as f:
        json.dump({"geometry": args.geom, "top": args.top,
                   "ports": {pn: {"dir": dd, "io": d.port_io[pn]} for pn, (dd, b) in d.port_net.items()},
                   "clocks": {pn: d.clocks[b] for pn, (dd, b) in d.port_net.items() if b in d.clocks}},
                  f, indent=1, sort_keys=True)
    tiles = sorted(a.tiles)
    with open(args.out + ".bits.v", "w") as f:
        f.write("// Generated by rf_pnr: baked configuration for %s on %s\n" % (args.top, args.geom))
        f.write("localparam [%d:0] RF_CFG = {\n" % (len(tiles) * A.BITS_PER_TILE - 1))
        f.write(",\n".join("\t512'h%0128X" % d.bits[xy] for xy in reversed(tiles)))
        f.write("\n};\n")
    # placement and routing for the explorer and other tools
    netname = dict(d.nl.netnames)
    route = {"geometry": args.geom, "top": args.top, "lcs": [], "nets": []}
    for lc in d.lcs:
        x, y, i = lc.slot
        t = a.tiles[(x, y)]
        v = d.bits[(x, y)]
        f = t.fieldmap()["lc%d_init" % i]
        route["lcs"].append({"name": lc.name, "x": x, "y": y, "i": i,
                             "init": (v >> f.bit) & 0xFFFF, "ff": bool(lc.ff),
                             "out": netname.get(lc.out, str(lc.out))})
    for net, (tree, pins) in sorted(d.trees.items(), key=lambda kv: str(kv[0])):
        pips = []
        for v, p in tree.items():
            if p is not None:
                pips.append([p[0], v, p[1].name, p[2].name, p[3]])
        route["nets"].append({"name": netname.get(net, str(net)), "src": d.jobs[net][0], "pips": pips})
    route["ports"] = {pn: d.port_io[pn] for pn in d.port_net}
    route["bits"] = {"%d_%d" % xy: "%X" % v for xy, v in d.bits.items() if v}
    with open(args.out + ".route.json", "w") as f:
        json.dump(route, f)
    used_wires = sum(len(t[0]) - 1 for t in d.trees.values())
    rpt = ["design %s on %s" % (args.top, args.geom),
           "logic cells %d / %d (%d with flip-flop)" % (len(d.lcs), len(d.slots()),
                                                       sum(1 for lc in d.lcs if lc.ff)),
           "nets routed %d, routing nodes used %d, iterations %d" % (len(d.trees), used_wires, d.route_iters),
           "clocks %s" % {pn: "GCLK%d" % d.clocks[b] for pn, (dd, b) in d.port_net.items() if b in d.clocks},
           "image %d bytes, CRC 0x%08X" % (len(img), struct.unpack("<I", img[12:16])[0])]
    rpt += ["port %-10s %-6s IO%d" % (pn, dd, d.port_io[pn]) for pn, (dd, b) in sorted(d.port_net.items())]
    with open(args.out + ".rpt", "w") as f:
        f.write("\n".join(rpt) + "\n")
    print("\n".join(rpt[:5]))


if __name__ == "__main__":
    main()
