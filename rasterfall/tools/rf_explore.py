#!/usr/bin/env python3
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# rf_explore: data for the fabric explorer (tools/explorer/index.html),
# straight from gen/arch.py, plus routed designs from rf_pnr (.route.json).
#   rf_explore.py OUTDIR [design.route.json ...]
# writes OUTDIR/fabric_GEOM.json for every geometry and OUTDIR/designs.json.

import json
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "gen"))
import arch as A  # noqa: E402


def fabric(g):
    a = A.by_name(g)
    names = sorted(a.nodes)
    idx = {n: i for i, n in enumerate(names)}
    tiles = []
    for (x, y), t in sorted(a.tiles.items()):
        tiles.append({
            "x": x, "y": y, "k": t.kind, "n": t.nbits,
            "f": [[f.name, f.bit, f.width] for f in t.fields],
            "m": [[m.name, idx[m.dst], m.bit, m.width, [idx[s] for s in m.srcs]] for m in t.muxes],
        })
    io = a.io_order()
    return {
        "geom": g, "w": a.width, "h": a.height, "ram_x": a.ram_x, "rows": a.rows,
        "io": [list(p) for p in io], "gclk": list(a.gclk_pins()),
        "geometry_word": a.geometry_word(), "words_per_tile": A.WORDS_PER_TILE,
        "lcs": A.LCS, "nsgl": A.NSGL, "nquad": A.NQUAD, "qlen": A.QLEN,
        "nodes": names, "tiles": tiles,
        "stats": {"muxes": sum(len(t.muxes) for t in a.tiles.values()),
                  "pips": sum(len(m.srcs) for t in a.tiles.values() for m in t.muxes),
                  "bits": sum(t.nbits for t in a.tiles.values()),
                  "words": sum((t.nbits + 31) // 32 for t in a.tiles.values())},
    }


def main():
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)
    for g in ("full", "r4x4", "r2x2"):
        with open(os.path.join(out, "fabric_%s.json" % g), "w") as f:
            json.dump(fabric(g), f, separators=(",", ":"))
    designs = []
    for p in sys.argv[2:]:
        r = json.load(open(p))
        r["file"] = os.path.basename(p)
        designs.append(r)
    with open(os.path.join(out, "designs.json"), "w") as f:
        json.dump(designs, f, separators=(",", ":"))
    shutil.copy(os.path.join(HERE, "explorer", "index.html"), os.path.join(out, "index.html"))


if __name__ == "__main__":
    main()
