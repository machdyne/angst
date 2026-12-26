#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# rf_mkbaked: wrapper with the same ports as the original design that runs
# the generated fabric core with the configuration as constants (emulation
# build B, and the formal equivalence check).
#   rf_mkbaked.py OUT_PREFIX > baked.v   (uses OUT_PREFIX.pins.json, .bits.v)

import json
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gen"))
import arch as A  # noqa: E402


def main():
    prefix = sys.argv[1]
    name = sys.argv[2] if len(sys.argv) > 2 else None
    pj = json.load(open(prefix + ".pins.json"))
    g, top = pj["geometry"], pj["top"]
    a = A.by_name(g)
    nio = len(a.io_order())
    ports = {}
    for pn, p in pj["ports"].items():
        m = re.match(r"^(.*)\[(\d+)\]$", pn)
        base, idx = (m.group(1), int(m.group(2))) if m else (pn, None)
        ports.setdefault(base, {"dir": p["dir"], "bits": {}})["bits"][idx] = p["io"]
    L = []
    w = L.append
    decl = []
    for base, p in sorted(ports.items()):
        bits = p["bits"]
        width = 1 if None in bits else max(bits) + 1
        decl.append("\t%s wire [%d:0] %s" % (p["dir"] if p["dir"] in ("input", "inout") else "output",
                                              width - 1, base))
    w("module %s (\n%s\n);" % (name or ("baked_" + top), ",\n".join(decl)))
    w('`include "%s.bits.v"' % os.path.abspath(prefix))
    w("\twire [%d:0] pad_in, pad_out, pad_oe, pad_pu, pad_st;" % (nio - 1))
    used = set()
    for base, p in sorted(ports.items()):
        for idx, io in p["bits"].items():
            s = base if idx is None else "%s[%d]" % (base, idx)
            used.add(io)
            if p["dir"] == "input":
                w("\tassign pad_in[%d] = %s;" % (io, s))
            elif p["dir"] == "inout":
                w("\tassign %s = pad_oe[%d] ? pad_out[%d] : 1'bz;" % (s, io, io))
                w("\tassign pad_in[%d] = %s;" % (io, s))
            else:
                w("\tassign %s = pad_out[%d];" % (s, io))
    for io in range(nio):
        if io not in used:
            w("\tassign pad_in[%d] = 1'b0;" % io)
    nrb = max(1, a.ram_blocks)
    w("\trasterfall_core_%s #(.BAKED(1), .RF_CFG(RF_CFG), .RF_RAMINIT(RF_RAMINIT)) core (.cfg_clk(1'b0),"
      " .cfg_we(1'b0), .cfg_addr(16'd0),"
      " .cfg_wdata(32'd0), .cfg_raddr(16'd0), .cfg_rdata(), .gsr(1'b0), .enable(1'b1), .ramcfg(1'b0),"
      " .ram_cfg_we(%d'd0), .ram_cfg_re(%d'd0), .ram_cfg_busy(), .ram_cfg_addr(7'd0), .ram_cfg_wdata(32'd0),"
      " .ram_cfg_rdata(),"
      " .clk_int(1'b0), .pad_in(pad_in), .pad_out(pad_out), .pad_oe(pad_oe), .pad_pu(pad_pu), .pad_st(pad_st));" %
      (g, nrb, nrb))
    w("endmodule")
    print("\n".join(L))


if __name__ == "__main__":
    main()
