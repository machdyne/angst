#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# rf_mktb: test bench that loads an image into the fabric through the
# configuration port, reads every word back, enables the fabric and compares
# it with the original design under random inputs.
#   rf_mktb.py OUT_PREFIX CYCLES > tb.v      (uses OUT_PREFIX.pins.json)

import json
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "gen"))
import arch as A  # noqa: E402


def main():
    prefix, cycles = sys.argv[1], int(sys.argv[2])
    pj = json.load(open(prefix + ".pins.json"))
    g, top = pj["geometry"], pj["top"]
    a = A.by_name(g)
    nio = len(a.io_order())
    ports = {}
    for pn, p in pj["ports"].items():
        m = re.match(r"^(.*)\[(\d+)\]$", pn)
        base, idx = (m.group(1), int(m.group(2))) if m else (pn, None)
        ports.setdefault(base, {"dir": p["dir"], "bits": {}})["bits"][idx] = p["io"]
    clocks = set(pj["clocks"])
    L = []
    w = L.append
    w("`timescale 1ns/1ps")
    w("module tb;")
    w("\treg cclk = 0, rst_n = 0;\n\talways #3 cclk = ~cclk;")
    w("\treg [15:0] addr = 0; reg we = 0, re = 0; reg [31:0] wdata = 0;")
    w("\twire ready, rvalid, en; wire [31:0] rdata;")
    w("\treg [%d:0] pin = 0; wire [%d:0] po, poe, ppu, pst;" % (nio - 1, nio - 1))
    w("\trasterfall_fabric_%s dut (.cfg_clk(cclk), .cfg_rst_n(rst_n), .cfg_addr(addr), .cfg_we(we),"
      " .cfg_wdata(wdata), .cfg_re(re), .cfg_ready(ready), .cfg_rvalid(rvalid), .cfg_rdata(rdata),"
      " .clk_int(1'b0), .pad_in(pin), .pad_out(po), .pad_oe(poe), .pad_pu(ppu), .pad_st(pst), .enabled(en));" % g)
    conns = []
    for base, p in sorted(ports.items()):
        bits = p["bits"]
        width = 1 if None in bits else max(bits) + 1
        if p["dir"] == "input":
            w("\treg [%d:0] r_%s = 0;" % (width - 1, base))
        else:
            w("\twire [%d:0] r_%s;" % (width - 1, base))
        conns.append(".%s(r_%s)" % (base, base))
    w("\t%s ref (%s);" % (top, ", ".join(conns)))
    # bidirectional pins: a bus with a weak pull-up and an external driver
    # (xd/xv) that drives only while the fabric does not; the reference sees
    # the same bus
    for base, p in sorted(ports.items()):
        if p["dir"] != "inout":
            continue
        for idx, io in sorted(p["bits"].items(), key=lambda kv: kv[0] or 0):
            rb = "r_%s%s" % (base, "" if idx is None else "[%d]" % idx)
            w("\treg xd_%d = 0, xv_%d = 0;" % (io, io))
            w("\twire fab_%d = poe[%d] ? po[%d] : (xd_%d ? xv_%d : 1'b1);" % (io, io, io, io, io))
            w("\talways @(*) pin[%d] = fab_%d;" % (io, io))
            w("\tassign (pull1, pull0) %s = 1'b1;" % rb)
            w("\tassign %s = (xd_%d && !poe[%d]) ? xv_%d : 1'bz;" % (rb, io, io, io))
    # drive fabric pads from the reference inputs
    for base, p in sorted(ports.items()):
        if p["dir"] == "input":
            for idx, io in sorted(p["bits"].items(), key=lambda kv: kv[0] or 0):
                w("\talways @(*) pin[%d] = r_%s%s;" % (io, base, "" if idx is None else "[%d]" % idx))
    w("\tinteger errors = 0, n, fd, r, k; reg [15:0] fa; reg [31:0] fdat, got;")
    w("""\ttask wr(input [15:0] a, input [31:0] d); begin
\t\t@(negedge cclk); while (!ready) @(negedge cclk);
\t\taddr = a; wdata = d; we = 1; @(negedge cclk); we = 0; end endtask
\ttask rd(input [15:0] a, output [31:0] d); begin
\t\t@(negedge cclk); while (!ready) @(negedge cclk);
\t\taddr = a; re = 1; @(negedge cclk); re = 0;
\t\t@(posedge cclk); #1; while (!rvalid) begin @(posedge cclk); #1; end d = rdata; end endtask""")
    # compare task
    w("\ttask check; begin")
    for base, p in sorted(ports.items()):
        if p["dir"] != "inout":
            continue
        for idx, io in sorted(p["bits"].items(), key=lambda kv: kv[0] or 0):
            rb = "r_%s%s" % (base, "" if idx is None else "[%d]" % idx)
            # an x on the reference bus means contention there: not compared
            w("\t\tif (%s !== 1'bx && fab_%d !== %s) begin errors = errors + 1;"
              " if (errors < 10) $display(\"%%0t %s (pin): fabric %%b ref %%b\", $time, fab_%d, %s); end" %
              (rb, io, rb, base + ("" if idx is None else "[%d]" % idx), io, rb))
    for base, p in sorted(ports.items()):
        if p["dir"] != "output":
            continue
        for idx, io in sorted(p["bits"].items(), key=lambda kv: kv[0] or 0):
            rb = "r_%s%s" % (base, "" if idx is None else "[%d]" % idx)
            # an undefined reference bit (e.g. RAM output before its first
            # read) allows any fabric value
            w("\t\tif (poe[%d] !== 1'b1 || (%s !== 1'bx && po[%d] !== %s)) begin errors = errors + 1;"
              " if (errors < 10) $display(\"%%0t %s: fabric %%b ref %%b\", $time, po[%d], %s); end" %
              (io, rb, io, rb, base + ("" if idx is None else "[%d]" % idx), io, rb))
    w("\tend endtask")
    w("\ttask randomize; begin")
    for base, p in sorted(ports.items()):
        if p["dir"] == "inout":
            for idx, io in sorted(p["bits"].items(), key=lambda kv: kv[0] or 0):
                w("\t\txd_%d = (($random & 3) == 0); xv_%d = $random;" % (io, io))
    for base, p in sorted(ports.items()):
        if p["dir"] != "input" or base in clocks:
            continue
        if re.search(r"rst|reset", base):
            w("\t\tr_%s = (($random & 31) == 0);" % base)
        else:
            w("\t\tr_%s = $random;" % base)
    w("\tend endtask")
    clk = sorted(clocks)[0] if clocks else None
    w("\tinitial begin")
    w("\t\tfd = $fopen(\"%s.cfg.hex\", \"r\"); n = 0;" % os.path.abspath(prefix))
    w("\t\t#20 rst_n = 1;")
    w("\t\twhile ($fscanf(fd, \"%h %h\\n\", fa, fdat) == 2) begin wr(fa, fdat); n = n + 1; end")
    w("\t\t$fclose(fd);")
    w("\t\tfd = $fopen(\"%s.cfg.hex\", \"r\");" % os.path.abspath(prefix))
    w("\t\twhile ($fscanf(fd, \"%h %h\\n\", fa, fdat) == 2) begin rd(fa, got);"
      " if (got !== fdat) begin errors = errors + 1; $display(\"readback %h: %h != %h\", fa, got, fdat); end end")
    w("\t\t$fclose(fd);")
    # RAM contents: written and read back with CONTROL.RAMCFG = 1
    w("\t\tfd = $fopen(\"%s.ram.hex\", \"r\");" % os.path.abspath(prefix))
    w("\t\tif (fd != 0) begin wr(16'h7F02, 32'h4);")
    w("\t\t\twhile ($fscanf(fd, \"%h %h\\n\", fa, fdat) == 2) begin wr(fa, fdat); n = n + 1; end")
    w("\t\t\t$fclose(fd);")
    w("\t\t\tfd = $fopen(\"%s.ram.hex\", \"r\");" % os.path.abspath(prefix))
    w("\t\t\twhile ($fscanf(fd, \"%h %h\\n\", fa, fdat) == 2) begin rd(fa, got);"
      " if (got !== fdat) begin errors = errors + 1; $display(\"RAM readback %h: %h != %h\", fa, got, fdat); end end")
    w("\t\t\t$fclose(fd); wr(16'h7F02, 32'h0); end")
    w("\t\twr(16'h7F02, 32'h1); repeat (6) @(posedge cclk);")
    w("\t\t$display(\"loaded %0d words, readback errors %0d\", n, errors);")
    if clk:
        w("\t\tfor (k = 0; k < %d; k = k + 1) begin" % cycles)
        # the first cycle is not compared: at time 0 the reference model sees
        # the clock go from x to 0 (a falling edge) while the fabric is disabled
        w("\t\t\t#5 randomize; #5 r_%s = 1'b0; #4 if (k > 0) check; #6 r_%s = 1'b1; #4 if (k > 0) check; #1;" % (clk, clk))
        w("\t\tend")
    else:
        w("\t\tfor (k = 0; k < %d; k = k + 1) begin randomize; #5 check; end" % cycles)
    w('\t\tif (errors == 0) $display("PASS %s on %s: %d cycles");' % (top, g, cycles))
    w('\t\telse $display("FAIL %s on %s: %%0d errors", errors);' % (top, g))
    w("\t\t$finish;\n\tend\nendmodule")
    print("\n".join(L))


if __name__ == "__main__":
    main()
