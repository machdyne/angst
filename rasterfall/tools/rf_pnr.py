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
import rf_timing  # noqa: E402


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
        # carry-chain cell: LUT pins fixed (phys[p] = net, constant or None
        # for pin p = 0..2; I3 = CI), init in pin order; chain = (id, k)
        self.carry = None      # dict: i1, i2 (nets/constants) or None
        self.phys = None
        self.chain = None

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
    # tri-state drivers: pad net -> (A, E); the pad (I/O tile input) is the
    # source of the pad net for logic that reads the pin
    tbuf = {}
    for cn, c in nl.cells.items():
        if c["type"] == "RF_TBUF":
            cc = {k: v[0] for k, v in c["connections"].items()}
            if cc["Y"] in tbuf:
                raise PnrError("pin net with more than one tri-state driver (%s)" % cn)
            tbuf[cc["Y"]] = (cc["A"], cc["E"])
            for p_ in ("A", "E"):
                users.setdefault(cc[p_], []).append((cn, p_))
    # the pad of a tri-state net is the port declared inout (else the first
    # output on that net); other ports on the net are ordinary outputs
    pad_port = {}
    for pn, d, b in nl.port_bits():
        if b in tbuf and (d == "inout" or b not in pad_port):
            if d == "inout" or nl.ports[pn.split("[")[0]][0] != "inout":
                pad_port.setdefault(b, pn)
                if d == "inout":
                    pad_port[b] = pn
    for y in tbuf:
        if y not in pad_port:
            raise PnrError("tri-state driver not on a top-level pin (internal tri-states are not supported)")
    nl.pad_port = pad_port
    for pn, d, b in nl.port_bits():
        if d == "input" or (d == "inout" and b not in tbuf) or pad_port.get(b) == pn:
            drivers[b] = ("port", pn)
        else:
            users.setdefault(b, []).append(("port", pn))
    for cn, c in nl.cells.items():
        if c["type"] == "RF_TBUF":
            continue
        if c["type"] not in ("RF_LUT4", "RF_FF", "RF_CARRY", "RF_RAM512X8"):
            raise PnrError("unsupported cell %s (%s)" % (cn, c["type"]))
        if c["type"] == "RF_RAM512X8":
            for k, b in enumerate(c["connections"]["DO"]):
                drivers[b] = (cn, "DO%d" % k)
            for p_, bs in c["connections"].items():
                if p_ != "DO":
                    for b in bs:
                        users.setdefault(b, []).append((cn, p_))
            continue
        outpin = {"RF_LUT4": "O", "RF_FF": "Q", "RF_CARRY": "CO"}[c["type"]]
        for pin, bits in c["connections"].items():
            b = bits[0]
            if pin == outpin:
                drivers[b] = (cn, pin)
            else:
                users.setdefault(b, []).append((cn, pin))
    lcs = []
    used_luts = set()
    chains, lut_lc = pack_chains(nl, drivers, users, lcs, used_luts)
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
        d = conn["D"]
        drv = drivers.get(d)
        # a flip-flop fed only by a carry cell's sum joins that cell
        if drv and drv[0] in lut_lc and len(users.get(d, [])) == 1 and not lut_lc[drv[0]].ff:
            clc = lut_lc[drv[0]]
            clc.ff = ff
            clc.out = q
            continue
        lc = LC(cn)
        lc.ff = ff
        lc.out = q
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
    rams = [RAM(cn, c) for cn, c in sorted(nl.cells.items()) if c["type"] == "RF_RAM512X8"]
    return lcs, drivers, users, chains, rams, tbuf


SUM_PASS = 0xFF00          # LUT output = I3 (the carry), for a carry-out cell


class RAM:
    """One RF_RAM512X8 cell; placed on a RAM block (index b)."""
    PINS_LO = ["addr%d" % i for i in range(9)] + ["we"]
    PINS_HI = ["di%d" % i for i in range(8)] + ["en"]

    def __init__(self, name, c):
        self.name = name
        cn = c["connections"]
        self.clk = cn["CLK"][0]
        self.pins = {"en": cn["EN"][0], "we": cn["WE"][0]}
        for i in range(9):
            self.pins["addr%d" % i] = cn["ADDR"][i]
        for i in range(8):
            self.pins["di%d" % i] = cn["DI"][i]
        self.do = list(cn["DO"])
        pr = c["parameters"]
        self.init = parse_bits(pr.get("INIT", "0"))
        self.clk_inv = 0 if parse_bits(pr.get("CLK_POL", "1")) else 1
        self.block = None

    def nets_in(self):
        return [n for n in self.pins.values() if not const_net(n)]


def pack_chains(nl, drivers, users, lcs, used_luts):
    """RF_CARRY cells -> chains of logic cells with fixed LUT pins.
    Cell k of a chain holds carry k and the sum LUT whose I3 is carry k's CI
    (same I1/I2 nets). After the last carry, one more cell takes the LUT
    whose I3 is the last CO, or passes the CO out if other logic uses it.
    A chain whose first CI is a signal starts with an injection cell
    (I1 = signal, I2 = 0, CI = 1: CO = signal)."""
    carries = {cn: {k: v[0] for k, v in c["connections"].items()}
               for cn, c in nl.cells.items() if c["type"] == "RF_CARRY"}
    if not carries:
        return [], {}
    by_ci = {}
    for cn, cc in carries.items():
        if not const_net(cc["CI"]):
            by_ci.setdefault(cc["CI"], []).append(cn)
    co_of = {cc["CO"]: cn for cn, cc in carries.items()}
    luts_by_i3 = {}
    for cn, c in nl.cells.items():
        if c["type"] == "RF_LUT4":
            i3 = c["connections"]["I3"][0]
            if not const_net(i3):
                luts_by_i3.setdefault(i3, []).append(cn)
    lut_lc = {}
    chains = []

    def lconn(ln):
        return {k: v[0] for k, v in nl.cells[ln]["connections"].items()}

    def sum_lut(ci, i1, i2):
        for ln in luts_by_i3.get(ci, []):
            lc_ = lconn(ln)
            if ln not in used_luts and lc_["I1"] == i1 and lc_["I2"] == i2:
                return ln
        return None

    def cell_from_lut(lc, ln):
        c = lconn(ln)
        init = parse_bits(nl.cells[ln]["parameters"]["INIT"])
        # pin 0 may be any net; fold a constant I0 into the function
        if const_net(c["I0"]):
            v = const_val(c["I0"])
            new = 0
            for p in range(16):
                if (init >> ((p & ~1) | v)) & 1:
                    new |= 1 << p
            init, i0 = new, None
        else:
            i0 = c["I0"]
        lc.init = init
        lc.out = c["O"]
        used_luts.add(ln)
        lut_lc[ln] = lc
        return i0

    starts = [cn for cn, cc in carries.items() if cc["CI"] not in co_of]
    for cid, start in enumerate(sorted(starts)):
        chain = []
        cn = start
        ci0 = carries[start]["CI"]
        if not const_net(ci0):
            inj = LC("%s$inject" % start)
            inj.carry = {"i1": ci0, "i2": "0", "cin": "1"}
            inj.phys = [None, ci0, "0"]
            chain.append(inj)
        while cn is not None:
            cc = carries[cn]
            lc = LC(cn)
            lc.carry = {"i1": cc["I1"], "i2": cc["I2"]}
            if not chain:
                lc.carry["cin"] = cc["CI"] if const_net(cc["CI"]) else "1"
            ln = sum_lut(cc["CI"], cc["I1"], cc["I2"])
            i0 = cell_from_lut(lc, ln) if ln else None
            lc.phys = [i0, cc["I1"], cc["I2"]]
            chain.append(lc)
            nxt = [n for n in by_ci.get(cc["CO"], []) if n in carries]
            if len(nxt) > 1:
                raise PnrError("carry %s drives more than one carry" % cn)
            # other users of an inner CO (beside the next carry and its sum)
            if nxt:
                others = [u for u in users.get(cc["CO"], [])
                          if u[0] != nxt[0] and not (u[0] in luts_by_i3.get(cc["CO"], []) and u[1] == "I3")]
                if others:
                    raise PnrError("carry %s: inner carry-out used by other logic (not supported yet)" % cn)
            cn = nxt[0] if nxt else None
        last_co = carries[chain[-1].name]["CO"] if chain[-1].name in carries else None
        cos = users.get(last_co, []) if last_co is not None else []
        if cos:
            tail = LC("%s$cout" % chain[-1].name)
            tail.carry = {"i1": "0", "i2": "0"}
            luts = [ln for ln in luts_by_i3.get(last_co, []) if ln not in used_luts]
            others = [u for u in cos if not (u[0] in luts and u[1] == "I3")]
            if len(luts) == 1 and not others:
                c = lconn(luts[0])
                i0 = cell_from_lut(tail, luts[0])
                tail.phys = [i0, c["I1"], c["I2"]]
                tail.carry = {"i1": c["I1"], "i2": c["I2"]}
            elif not luts:
                tail.init = SUM_PASS
                tail.out = last_co
                tail.phys = [None, "0", "0"]
            else:
                raise PnrError("carry-out of %s used by several cells (not supported yet)" % chain[-1].name)
            chain.append(tail)
        for k, lc in enumerate(chain):
            lc.chain = (cid, k)
            lc.ins = [n for n in lc.phys if n is not None and not const_net(n)]
            lcs.append(lc)
        chains.append(chain)
    return chains, lut_lc


# ---------------------------------------------------------------- placement

PCF_OPTS = ("pullup", "schmitt")


def read_pcf(path):
    """set_io [-pullup yes|no] [-schmitt yes|no] <port> <IOn | n>
    Returns ({port: io}, {port: {option: 0/1}})."""
    pins, opts = {}, {}
    if not path:
        return pins, opts
    for line in open(path):
        line = line.split("#")[0].strip()
        if not line:
            continue
        f = line.split()
        if f[0] != "set_io":
            raise PnrError("bad pcf line: %s" % line)
        f = f[1:]
        o = {}
        while f and f[0].startswith("-"):
            name = f[0][1:].lower()
            if name not in PCF_OPTS or len(f) < 2 or f[1].lower() not in ("yes", "no", "1", "0"):
                raise PnrError("bad pcf option in: %s" % line)
            o[name] = 1 if f[1].lower() in ("yes", "1") else 0
            f = f[2:]
        if len(f) != 2:
            raise PnrError("bad pcf line: %s" % line)
        n = f[1].upper()
        pins[f[0]] = int(n[2:]) if n.startswith("IO") else int(n)
        if o:
            opts[f[0]] = o
    return pins, opts


class Design:
    def __init__(self, a, nl, pcf, seed):
        self.a, self.nl = a, nl
        self.rng = random.Random(seed)
        self.lcs, self.drivers, self.users, self.chains, self.rams, self.tbuf = pack(nl)
        if len(self.rams) > a.ram_blocks:
            raise PnrError("design needs %d RAM blocks, fabric has %d" % (len(self.rams), a.ram_blocks))
        self.lc_by_out = {lc.out: lc for lc in self.lcs}
        self.ios = a.io_order()
        self.g0, self.g1 = a.gclk_pins()
        pins, self.io_opts = read_pcf(pcf)
        for pn in self.io_opts:
            if pn not in {p_ for p_, d_, b_ in nl.port_bits()}:
                raise PnrError("pcf options for unknown port %s" % pn)
        self.assign_io(pins)

    def assign_io(self, pcf):
        pb = self.nl.port_bits()
        clocks = sorted({lc.ff["clk"] for lc in self.lcs if lc.ff} | {r.clk for r in self.rams})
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
        # a pin with a tri-state driver is bidirectional ("inout")
        self.port_net = {pn: ("inout" if self.nl.pad_port.get(b) == pn or d == "inout" else
                              ("output" if b in self.tbuf else d), b) for pn, d, b in pb}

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

        # carry chains: consecutive cells from cell 0 of a logic tile, on
        # into the logic tiles above
        def chain_slots(xy, n):
            x, y = xy
            out = []
            while len(out) < n:
                t = a.tiles.get((x, y))
                if t is None or t.kind != "logic":
                    return None
                out += [(x, y, i) for i in range(min(A.LCS, n - len(out)))]
                y += 1
            return out

        def put_chain(ch, ss):
            done = []
            for lc, s in zip(ch, ss):
                if s in self.occ or not fits(lc, s[:2]):
                    for d in done:
                        take(d)
                    return False
                put(lc, s)
                done.append(lc)
            return True

        starts = [xy for xy, t in sorted(a.tiles.items()) if t.kind == "logic"]
        self.chain_slots, self.put_chain, self.starts = chain_slots, put_chain, starts
        in_chain = set()
        for ch in sorted(self.chains, key=len, reverse=True):
            for st in starts:
                ss = chain_slots(st, len(ch))
                if ss and put_chain(ch, ss):
                    break
            else:
                raise PnrError("no room for a carry chain of %d cells" % len(ch))
            in_chain |= {lc.name for lc in ch}
        self.in_chain = in_chain
        order = sorted((lc for lc in self.lcs if lc.name not in in_chain),
                       key=lambda lc: (lc.key() is None, str(lc.key())))
        for lc in order:
            for s in slots:
                if s not in self.occ and fits(lc, s[:2]):
                    put(lc, s)
                    break
            else:
                raise PnrError("no legal slot for %s (control sets)" % lc.name)
        # RAM blocks: block b = tiles (ram_x, 1 + 2b) and (ram_x, 2 + 2b)
        for b, r in enumerate(self.rams):
            r.block = b
        # nets: terminals are LCs, RAMs or fixed I/O positions
        self.nets = {}
        for r in self.rams:
            for nn in r.do:
                if not const_net(nn):
                    self.nets.setdefault(nn, set()).add(("ram", r))
            for nn in r.nets_in():
                if nn in self.clocks:
                    raise PnrError("clock net used as RAM data (%s)" % r.name)
                self.nets.setdefault(nn, set()).add(("ram", r))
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
                    all(u[0] != "port" and self.nl.cells[u[0]]["type"] in ("RF_FF", "RF_RAM512X8")
                        and u[1] == "CLK" for u in self.users.get(b, [])):
                continue
            self.nets.setdefault(b, set()).add(("io", self.ios[self.port_io[pn]]))
            if b in self.tbuf and self.nl.pad_port.get(b) == pn:
                for kind, nn in zip(("ioo", "ioe"), self.tbuf[b]):
                    if nn in self.clocks:
                        raise PnrError("clock net used as pin data/enable (%s)" % pn)
                    if not const_net(nn):
                        self.nets.setdefault(nn, set()).add((kind, self.ios[self.port_io[pn]]))
        # sorted terminals: object sets iterate in memory-address order, which
        # would make routing (and the image) differ from run to run
        def termkey(t):
            return (t[0], t[1].name if t[0] in ("lc", "ram") else str(t[1]))
        self.nets = {n: sorted(t, key=termkey) for n, t in self.nets.items() if len(t) > 1}
        self.lc_nets = {}
        for n, terms in self.nets.items():
            for kind, v in terms:
                if kind in ("lc", "ram"):
                    self.lc_nets.setdefault(v.name, []).append(n)

        def pos(term):
            kind, v = term
            if kind == "lc":
                return v.slot[:2]
            if kind == "ram":
                return (a.ram_x, 1.5 + 2 * v.block)
            return v

        def hpwl(n):
            xs, ys = zip(*(pos(t) for t in self.nets[n]))
            return (max(xs) - min(xs)) + (max(ys) - min(ys))

        cost = {n: hpwl(n) for n in self.nets}
        total = sum(cost.values())
        movable = [lc for lc in self.lcs if lc.name not in in_chain]
        if not (self.lcs or self.rams) or not self.nets:
            self.wirelength = total
            return
        p_chain = len(self.chains) / float(len(self.chains) + len(movable)) if (self.chains or movable) else 0.0

        def move_chain(ch, T):
            """Move a chain to a random start; normal cells in the way go to
            the chain's old slots. Returns the cost change or None."""
            nonlocal total
            ss = chain_slots(self.rng.choice(starts), len(ch))
            old = [lc.slot for lc in ch]
            if not ss or ss == old:
                return None
            blockers = [self.occ[s] for s in ss if s in self.occ and self.occ[s] not in ch]
            if any(b.name in in_chain for b in blockers):
                return None
            bslots = [b.slot for b in blockers]
            for lc in ch:
                take(lc)
            for b in blockers:
                take(b)

            def undo(placed_chain, placed_b):
                for b in placed_b:
                    take(b)
                if placed_chain:
                    for lc in ch:
                        take(lc)
                for lc, s0 in zip(ch, old):
                    put(lc, s0)
                for b, s0 in zip(blockers, bslots):
                    put(b, s0)

            if not put_chain(ch, ss):
                undo(False, [])
                return None
            free = [s0 for s0 in old if s0 not in self.occ]
            placed_b = []
            for b in blockers:
                for s0 in free:
                    if s0 not in self.occ and fits(b, s0[:2]):
                        put(b, s0)
                        placed_b.append(b)
                        break
                else:
                    undo(True, placed_b)
                    return None
            touched = set()
            for lc in list(ch) + blockers:
                touched |= set(self.lc_nets.get(lc.name, []))
            newc = {n: hpwl(n) for n in touched}
            delta = sum(newc[n] - cost[n] for n in touched)
            if delta <= 0 or self.rng.random() < math.exp(-delta / T):
                cost.update(newc)
                total += delta
                return delta
            undo(True, placed_b)
            return None

        T = 2.0
        iters = max(100, int(8 * len(movable) ** 1.33))
        while T > 0.005:
            accepted = 0
            for _ in range(iters):
                if self.rams and self.rng.random() < 0.02:
                    # move a RAM to another block (swap with its user)
                    r = self.rng.choice(self.rams)
                    nb_ = self.rng.randrange(a.ram_blocks)
                    if nb_ == r.block:
                        continue
                    other = [q for q in self.rams if q.block == nb_]
                    ob = r.block
                    r.block = nb_
                    for q in other:
                        q.block = ob
                    touched = set(self.lc_nets.get(r.name, []))
                    for q in other:
                        touched |= set(self.lc_nets.get(q.name, []))
                    newc = {nn: hpwl(nn) for nn in touched}
                    delta = sum(newc[nn] - cost[nn] for nn in touched)
                    if delta <= 0 or self.rng.random() < math.exp(-delta / T):
                        cost.update(newc)
                        total += delta
                        accepted += 1
                    else:
                        r.block = ob
                        for q in other:
                            q.block = nb_
                    continue
                if self.chains and (not movable or self.rng.random() < p_chain):
                    if move_chain(self.rng.choice(self.chains), T) is not None:
                        accepted += 1
                    continue
                if not movable:
                    continue
                lc = self.rng.choice(movable)
                s = self.rng.choice(slots)
                if s == lc.slot:
                    continue
                other = self.occ.get(s)
                if other is not None and other.name in in_chain:
                    continue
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
                    if net in lc.ins and lc.phys is not None:
                        # carry-chain cell: fixed pins
                        for pp, pn in enumerate(lc.phys):
                            if pn == net:
                                sinks.append(("pin", (lc.name, pp), frozenset([n(x, y, "lc%d_i%d" % (i, pp))])))
                    elif net in lc.ins:
                        sinks.append(("lcin", lc, frozenset(n(x, y, "lc%d_i%d" % (i, j)) for j in range(4))))
                    if lc.ff and net in (lc.ff["ce"], lc.ff["sr"]):
                        for p in ("ce", "sr"):
                            if lc.ff[p] == net:
                                sinks.append(("ctl", (x, y, p), frozenset([n(x, y, p)])))
                elif kind == "ram":
                    r = v
                    xl, yl = a.ram_x, 1 + 2 * r.block
                    if net in r.do:
                        k = r.do.index(net)
                        src = n(xl, yl if k < 4 else yl + 1, "do%d" % k)
                    for p_, pn in r.pins.items():
                        if pn == net:
                            yy = yl if p_ in RAM.PINS_LO else yl + 1
                            sinks.append(("pin", (r.name, p_), frozenset([n(xl, yy, p_)])))
                elif kind in ("ioo", "ioe"):
                    x, y = v
                    pin = "o" if kind == "ioo" else "oe"
                    sinks.append((kind, (x, y), frozenset([n(x, y, pin)])))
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
            if lc.phys is not None:
                # carry-chain cell: pins fixed, I3 = CI, constant operands
                # from the input multiplexers
                setf(t, "lc%d_init" % i, lc.init)
                setf(t, "lc%d_i3ci" % i, 1)
                for pp, pn in enumerate(lc.phys):
                    if pn == "1":
                        tm, mm = muxof[n(x, y, "lc%d_i%d" % (i, pp))]
                        setmux(tm, mm, mm.srcs.index(A.C1))
                cid, k = lc.chain
                if k == 0:
                    setf(t, "cin_sel", 1 if lc.carry.get("cin") == "1" else 0)
                elif i == 0:
                    setf(t, "cin_sel", 2)
                self.lc_ff_bits(lc, t, x, y, i, setf, setmux, muxof, bits)
                continue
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
            self.lc_ff_bits(lc, t, x, y, i, setf, setmux, muxof, bits)
        # RAM blocks: clock and constant pins (contents: ram_words)
        for r in self.rams:
            xl, yl = a.ram_x, 1 + 2 * r.block
            tl = a.tiles[(xl, yl)]
            setf(tl, "clk_sel", self.clocks[r.clk])
            setf(tl, "clk_inv", r.clk_inv)
            for p_, pn in r.pins.items():
                if pn == "1":
                    yy = yl if p_ in RAM.PINS_LO else yl + 1
                    tm, mm = muxof[n(xl, yy, p_)]
                    setmux(tm, mm, mm.srcs.index(A.C1))
        self.io_bits(setf, setmux, muxof)
        self.bits = bits
        return bits

    def lc_ff_bits(self, lc, t, x, y, i, setf, setmux, muxof, bits):
        n = A.node
        if True:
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

    def io_bits(self, setf, setmux, muxof):
        a = self.a
        n = A.node
        gt = a.tiles[(0, 0)]
        for net, g in self.clocks.items():
            setf(gt, "gclk%d_src" % g, 1)
        for pn, (d, b) in self.port_net.items():
            x, y = self.ios[self.port_io[pn]]
            t = a.tiles[(x, y)]
            for o, v in self.io_opts.get(pn, {}).items():
                if v:
                    setf(t, o, 1)
            if d == "inout":
                if b in self.nets:
                    setf(t, "ie", 1)
                if b in self.tbuf and self.nl.pad_port.get(b) == pn:
                    av, ev = self.tbuf[b]
                    to, mo = muxof[n(x, y, "o")]
                    if av == "1":
                        setmux(to, mo, mo.srcs.index(A.C1))
                    toe, moe = muxof[n(x, y, "oe")]
                    if ev == "1":
                        setmux(toe, moe, moe.srcs.index(A.C1))
            elif d == "input":
                if b in self.nets:
                    setf(t, "ie", 1)
            else:
                to, mo = muxof[n(x, y, "o")]
                if const_net(b):
                    setmux(to, mo, mo.srcs.index(A.C1) if b == "1" else 0)
                toe, moe = muxof[n(x, y, "oe")]
                setmux(toe, moe, moe.srcs.index(A.C1))

    def words(self):
        w = {}
        for (x, y), v in self.bits.items():
            for k in range(A.WORDS_PER_TILE):
                w[self.a.word_addr(x, y, k)] = (v >> (32 * k)) & 0xFFFFFFFF
        return w

    def ram_words(self):
        """Initial contents of the used RAM blocks: configuration address
        0x1000 + 0x80 * block + word; byte i of a word = RAM address 4*word+i
        (written with CONTROL.RAMCFG = 1)."""
        w = {}
        for r in self.rams:
            for k in range(128):
                w[0x1000 + 0x80 * r.block + k] = (r.init >> (32 * k)) & 0xFFFFFFFF
        return w

    def ram_init_param(self):
        v = 0
        for r in self.rams:
            v |= r.init << (4096 * r.block)
        return v


# ---------------------------------------------------------------- image

def make_image(a, words, flags=0, ram_words=None):
    body = b""
    for (x, y) in sorted(a.tiles):
        base = a.word_addr(x, y, 0)
        body += struct.pack("<I", (A.WORDS_PER_TILE << 16) | base)
        for k in range(A.WORDS_PER_TILE):
            body += struct.pack("<I", words.get(base + k, 0))
    # RAM contents: one record per used block (the loader sets RAMCFG for
    # records in 0x1000-0x11FF)
    ram_words = ram_words or {}
    for base in sorted({ad & ~0x7F for ad in ram_words}):
        body += struct.pack("<I", (128 << 16) | base)
        for k in range(128):
            body += struct.pack("<I", ram_words.get(base + k, 0))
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
    ramw = d.ram_words()
    img = make_image(a, words, ram_words=ramw)
    with open(args.out + ".bin", "wb") as f:
        f.write(img)
    with open(args.out + ".cfg.hex", "w") as f:
        for (x, y) in sorted(a.tiles):
            for k in range(A.WORDS_PER_TILE):
                ad = a.word_addr(x, y, k)
                f.write("%04x %08x\n" % (ad, words.get(ad, 0)))
    with open(args.out + ".ram.hex", "w") as f:
        for ad in sorted(ramw):
            f.write("%04x %08x\n" % (ad, ramw[ad]))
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
        nrb = max(1, a.ram_blocks)
        f.write("localparam [%d:0] RF_RAMINIT = %d'h%X;\n" % (nrb * 4096 - 1, nrb * 4096, d.ram_init_param()))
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
           "RAM blocks %d / %d%s" % (len(d.rams), a.ram_blocks,
                                     "".join(" (block %d)" % r.block for r in d.rams)),
           "nets routed %d, routing nodes used %d, iterations %d" % (len(d.trees), used_wires, d.route_iters),
           "clocks %s" % {pn: "GCLK%d" % d.clocks[b] for pn, (dd, b) in d.port_net.items() if b in d.clocks},
           "image %d bytes, CRC 0x%08X" % (len(img), struct.unpack("<I", img[12:16])[0])]
    try:
        rpt += rf_timing.report(d)
    except RecursionError:
        rpt += ["timing estimate: design too deep for the estimator"]
    rpt += ["port %-10s %-6s IO%d" % (pn, dd, d.port_io[pn]) for pn, (dd, b) in sorted(d.port_net.items())]
    with open(args.out + ".rpt", "w") as f:
        f.write("\n".join(rpt) + "\n")
    print("\n".join(rpt[:5]))


if __name__ == "__main__":
    main()
