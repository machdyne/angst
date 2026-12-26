#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# rf_timing: timing estimate of a placed and routed design (used by rf_pnr).
#
# Delay model: the per-arc delays measured by static timing analysis of a
# routed GF180MCU logic tile with latch configuration rows (asic/sta_tile.sh,
# datasheet "Switching characteristics"), typical corner (25 C, 3.3 V);
# the slow corner (125 C, 3.0 V) is about 2.03 x typical for every arc.
# Pad delays are not included. RAM block numbers are assumptions until the
# SRAM macro is characterised in place.

import re

SLOW = 2.03

# ns, typical
T = {
    "single": 1.85,    # wire -> switch box -> single, straight on
    "turn": 2.5,       # single, turning
    "quad": 2.8,       # quad -> quad (four tiles)
    "s2q": 3.6,        # single -> quad
    "q2s": 1.9,        # quad -> single
    "o2s": 1.85,       # cell output -> switch box -> single
    "o2q": 2.8,        # cell output -> switch box -> quad
    "lut": 6.9,        # cell input wire -> input mux -> LUT -> cell output
    "lut_i3": 5.1,     # the same through I3
    "setup": 6.3,      # cell input wire -> input mux -> LUT -> flip-flop, setup
    "clk_q": 3.75,     # clock -> flip-flop -> cell output
    "carry": 0.79,     # carry, one cell
    "pin_co": 2.8,     # I1/I2 wire -> input mux -> carry out
    "ci_out": 3.75,    # carry in -> LUT (I3) -> cell output
    "ci_setup": 3.15,  # carry in -> LUT -> flip-flop, setup
    "ctl_setup": 2.3,  # wire -> CE/SR multiplexer -> flip-flop, setup
    "ram_clk_q": 5.0,  # RAM clock -> DO (assumption)
    "ram_setup": 4.0,  # wire -> RAM pin multiplexer -> macro setup (assumption)
}

RE_S = re.compile(r"^s([NESW])\d+$")
RE_Q = re.compile(r"^q([NESW])\d+$")


def rel(node):
    return node.split("_", 1)[1]


def hop(parent, v):
    """Delay of one routing edge parent -> v (pins cost nothing here: the
    input multiplexer is part of the cell delays)."""
    r, rp = rel(v), rel(parent)
    ms, mq = RE_S.match(r), RE_Q.match(r)
    ps, pq = RE_S.match(rp), RE_Q.match(rp)
    if ms:
        if ps:
            return T["single"] if ps.group(1) == ms.group(1) else T["turn"]
        if pq:
            return T["q2s"]
        return T["o2s"]
    if mq:
        if ps:
            return T["s2q"]
        if pq:
            return T["quad"]
        return T["o2q"]
    return 0.0


class Timing:
    def __init__(self, d):
        self.d = d
        self.arr_cache = {}     # net -> {node: arrival}
        self.out_arr = {}       # net -> (arrival, start, trace)
        self.busy = set()
        lc_of_net = {}
        for lc in d.lcs:
            lc_of_net[lc.out] = lc
        self.lc_of_net = lc_of_net
        self.co_lc = {}         # chain links: cell -> previous cell in chain
        for ch in d.chains:
            for k in range(1, len(ch)):
                self.co_lc[ch[k].name] = ch[k - 1]

    # arrival at every node of a net's routing tree
    def tree_arrivals(self, net):
        if net in self.arr_cache:
            return self.arr_cache[net]
        src_arr, start, trace = self.net_source(net)
        tree = self.d.trees[net][0]
        arr = {}

        def at(v):
            if v in arr:
                return arr[v]
            p = tree[v]
            if p is None:
                arr[v] = src_arr
            else:
                arr[v] = at(p[0]) + hop(p[0], v)
            return arr[v]
        for v in tree:
            at(v)
        self.arr_cache[net] = (arr, start, trace)
        return self.arr_cache[net]

    def pin_arrival(self, net, pin_node):
        arr, start, trace = self.tree_arrivals(net)
        return arr.get(pin_node, max(arr.values())), start, trace

    def net_source(self, net):
        """(arrival at the driver's output, start point, trace)."""
        if net in self.out_arr:
            return self.out_arr[net]
        d = self.d
        drv = d.drivers.get(net)
        res = (0.0, "input", ["input %s" % net])
        if drv and drv[0] == "port":
            res = (0.0, "input", ["input %s" % drv[1]])
        elif net in self.lc_of_net:
            res = self.lc_out(self.lc_of_net[net])
        else:
            for r in d.rams:
                if net in r.do:
                    res = (T["ram_clk_q"], "ram", ["RAM %s DO" % r.name])
        self.out_arr[net] = res
        return res

    def lc_inputs(self, lc):
        """[(pin index, net, pin node)] of a cell's routed LUT inputs."""
        d = self.d
        x, y, i = lc.slot
        out = []
        if lc.phys is not None:
            for p, n in enumerate(lc.phys):
                if n is not None and n in d.trees:
                    out.append((p, n, "x%dy%d_lc%d_i%d" % (x, y, i, p)))
        else:
            for n in lc.ins:
                if n is not None and n in d.trees:
                    pn = d.trees[n][1].get(lc.name)
                    if pn:
                        out.append((int(pn.rsplit("_i", 1)[1]), n, pn))
        return out

    def carry_in(self, lc):
        """Arrival of a chain cell's carry in (from the previous cell)."""
        prev = self.co_lc.get(lc.name)
        if prev is None:
            return None
        best = None
        for p, n, pn in self.lc_inputs(prev):
            if p in (1, 2):
                a, s, tr = self.pin_arrival(n, pn)
                cand = (a + T["pin_co"], s, tr + ["carry %s" % prev.name])
                if best is None or cand[0] > best[0]:
                    best = cand
        ci = self.carry_in(prev)
        if ci is not None and (best is None or ci[0] + T["carry"] > best[0]):
            best = (ci[0] + T["carry"], ci[1], ci[2] + ["carry %s" % prev.name])
        return best

    def lc_out(self, lc):
        if lc.ff:
            return (T["clk_q"], "ff", ["FF %s" % lc.name])
        if lc.name in self.busy:
            return (0.0, "loop", ["loop at %s" % lc.name])
        self.busy.add(lc.name)
        best = (0.0, "const", ["const %s" % lc.name])
        for p, n, pn in self.lc_inputs(lc):
            a, s, tr = self.pin_arrival(n, pn)
            dly = T["lut_i3"] if p == 3 else T["lut"]
            if a + dly > best[0]:
                best = (a + dly, s, tr + ["LUT %s" % lc.name])
        ci = self.carry_in(lc) if lc.phys is not None else None
        if ci is not None and ci[0] + T["ci_out"] > best[0]:
            best = (ci[0] + T["ci_out"], ci[1], ci[2] + ["LUT %s (carry in)" % lc.name])
        self.busy.discard(lc.name)
        return best

    def endpoints(self):
        """[(arrival incl. setup, start kind, end kind, trace)]"""
        d = self.d
        eps = []
        for lc in d.lcs:
            if not lc.ff:
                continue
            for p, n, pn in self.lc_inputs(lc):
                a, s, tr = self.pin_arrival(n, pn)
                eps.append((a + T["setup"], s, "ff", tr + ["FF %s (D)" % lc.name]))
            ci = self.carry_in(lc) if lc.phys is not None else None
            if ci is not None:
                eps.append((ci[0] + T["ci_setup"], ci[1], "ff", ci[2] + ["FF %s (D, carry)" % lc.name]))
            x, y, i = lc.slot
            for c in ("ce", "sr"):
                n = lc.ff.get(c)
                if n in d.trees:
                    a, s, tr = self.pin_arrival(n, "x%dy%d_%s" % (x, y, c))
                    eps.append((a + T["ctl_setup"], s, "ff", tr + ["FF %s (%s)" % (lc.name, c.upper())]))
        for r in d.rams:
            xl, yl = d.a.ram_x, 1 + 2 * r.block
            for p_, n in r.pins.items():
                if n in d.trees:
                    yy = yl if p_.startswith(("addr", "we")) else yl + 1
                    a, s, tr = self.pin_arrival(n, "x%dy%d_%s" % (xl, yy, p_))
                    eps.append((a + T["ram_setup"], s, "ram", tr + ["RAM %s (%s)" % (r.name, p_)]))
        for pn, (dd, b) in d.port_net.items():
            x, y = d.ios[d.port_io[pn]]
            if dd == "output" and b in d.trees:
                a, s, tr = self.pin_arrival(b, "x%dy%d_o" % (x, y))
                eps.append((a, s, "output", tr + ["output %s" % pn]))
            elif dd == "inout" and b in d.tbuf and d.nl.pad_port.get(b) == pn:
                for nn, pin in zip(d.tbuf[b], ("o", "oe")):
                    if nn in d.trees:
                        a, s, tr = self.pin_arrival(nn, "x%dy%d_%s" % (x, y, pin))
                        eps.append((a, s, "output", tr + ["output %s (%s)" % (pn, pin.upper())]))
        return eps


def short(name):
    """Readable cell name: drop Yosys' generated prefixes."""
    n = re.sub(r"\$abc\$\d+\$auto\$blifparse\.cc:\d+:parse_blif\$", "lut", name)
    n = re.sub(r"\$auto\$ff\.cc:\d+:slice\$", "ff", n)
    n = re.sub(r"\$auto\$alumacc\.cc:\d+:replace_alu\$", "alu", n)
    n = n.replace(".g_chain.g_bit", "").replace(".carry", "")
    return n


def compact(trace):
    """Join runs of carry steps: 'carry chain (n cells)'."""
    out = []
    run = 0
    for step in trace:
        if step.startswith("carry "):
            run += 1
            continue
        if run:
            out.append("carry chain (%d cell%s)" % (run, "s" if run > 1 else ""))
            run = 0
        kind, _, name = step.partition(" ")
        out.append("%s %s" % (kind, short(name)))
    if run:
        out.append("carry chain (%d cells)" % run)
    return " -> ".join(out)


def report(d):
    """Report lines for rf_pnr."""
    t = Timing(d)
    eps = t.endpoints()
    lines = ["timing estimate (GF180MCU standard cells, latch rows; typical / slow corner;"
             " pads not included):"]
    reg = [e for e in eps if e[1] in ("ff", "ram") and e[2] in ("ff", "ram")]
    if reg:
        w = max(reg, key=lambda e: e[0])
        lines.append("  register to register: %.1f / %.1f ns -> f_max %.0f / %.0f MHz" %
                     (w[0], w[0] * SLOW, 1000.0 / w[0], 1000.0 / (w[0] * SLOW)))
        lines.append("    critical path: " + compact(w[3]))
    io = [e for e in eps if e[1] == "input" and e[2] == "output"]
    if io:
        w = max(io, key=lambda e: e[0])
        lines.append("  input to output: %.1f / %.1f ns" % (w[0], w[0] * SLOW))
        lines.append("    critical path: " + compact(w[3]))
    other = [e for e in eps if e not in reg and e not in io and e[1] != "const"]
    if other:
        w = max(other, key=lambda e: e[0])
        lines.append("  input to register / register to output: %.1f / %.1f ns" % (w[0], w[0] * SLOW))
    if not reg and not io and not other:
        lines.append("  no timed paths")
    return lines
