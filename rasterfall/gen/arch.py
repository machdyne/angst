# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Angst Rasterfall architecture description: the single source of truth for
# the fabric RTL (rasterfall_gen.py), the routing graph and configuration bit
# map (tools/rf_pnr.py, tools/rf_pack.py) and the datasheet tables.
#
# Coordinates: x grows east, y grows north. Directions are the direction of
# travel of a wire.

N, E, S, W = "N", "E", "S", "W"
DIRS = (N, E, S, W)
DELTA = {N: (0, 1), E: (1, 0), S: (0, -1), W: (-1, 0)}
REVERSE = {N: S, S: N, E: W, W: E}
LEFT = {N: W, W: S, S: E, E: N}
RIGHT = {N: E, E: S, S: W, W: N}

ARCH_VERSION = 2   # 2: uniform tiles (every tile of a kind is identical)
WORDS_PER_TILE = 16
BITS_PER_TILE = WORDS_PER_TILE * 32
LCS = 8          # logic cells per logic tile
NSGL = 8         # single wires per direction per tile
NQUAD = 2        # quad wires starting per direction per tile
QLEN = 4
ID_WORD = 0x4C534152  # "LSAR"

# constant sources (mux input 0 is always constant 0)
C0 = "c0"
C1 = "c1"
NC = "nc"   # a source slot whose wire does not exist at this position: tied 0

# Uniform tiles: every tile of a kind has the same multiplexers, sources (as
# relative names) and configuration bits, so that one hardened tile can be
# placed many times. Where a wire does not exist (at the fabric's edges) the
# slot stays and is tied to 0 ("nc"). Relative source names:
#   c0 c1 gclk0 gclk1     constants and global nets
#   is<D><k>  iq<D><k>    single / quad arriving here, travelling D
#   o<i>  i  do<n>        this tile's own outputs (cell, pad input, RAM)
# Directions that can arrive at / leave each kind of tile:
ARRIVE = {"logic": DIRS, "ram_lo": DIRS, "ram_hi": DIRS,
          "io_w": (W,), "io_e": (E,), "io_s": (S,), "io_n": (N,)}
LEAVE = {"logic": DIRS, "ram_lo": DIRS, "ram_hi": DIRS,
         "io_w": (E,), "io_e": (W,), "io_s": (N,), "io_n": (S,)}


def clog2(n):
    b = 0
    while (1 << b) < n:
        b += 1
    return b


class Mux:
    """A configuration-controlled multiplexer. srcs[0] is selected by the
    all-zero configuration and is always constant 0 (or the inert value)."""

    def __init__(self, name, dst, srcs, rel=None, dst_rel=None):
        self.name = name      # unique within the tile
        self.dst = dst        # node driven
        self.srcs = srcs      # list of node names (NC where not connected)
        self.rel = rel        # the same sources as relative names
        self.dst_rel = dst_rel
        self.width = max(1, clog2(len(srcs)))
        self.bit = None       # first config bit within the tile


class Field:
    def __init__(self, name, width):
        self.name = name
        self.width = width
        self.bit = None


class Tile:
    def __init__(self, arch, x, y, kind):
        self.arch, self.x, self.y, self.kind = arch, x, y, kind
        self.muxes = []      # routing and input multiplexers
        self.fields = []     # other configuration fields
        self.outputs = []    # nodes this tile drives from its logic
        self.inputs = []     # input pin nodes (driven by input muxes)

    @property
    def name(self):
        return "t%d_%d" % (self.x, self.y)

    def field(self, name, width):
        f = Field(name, width)
        self.fields.append(f)
        return f

    def allocate(self):
        bit = 0
        for f in self.fields:
            f.bit = bit
            bit += f.width
        for m in self.muxes:
            m.bit = bit
            bit += m.width
        assert bit <= BITS_PER_TILE, "%s uses %d bits" % (self.name, bit)
        self.nbits = bit

    def fieldmap(self):
        return {f.name: f for f in self.fields}


def node(x, y, name):
    return "x%dy%d_%s" % (x, y, name)


class Arch:
    def __init__(self, left=4, right=4, rows=8, ram=True):
        self.left, self.right, self.rows, self.ram = left, right, rows, ram
        self.width = 1 + left + (1 if ram else 0) + right + 1
        self.height = rows + 2
        self.ram_x = 1 + left if ram else None
        assert rows % 2 == 0
        self.ram_blocks = rows // 2 if ram else 0
        assert self.width <= 16 and self.height <= 16
        self.tiles = {}
        self.build()

    # ------------------------------------------------------------ grid
    def kind_at(self, x, y):
        W1, H1 = self.width - 1, self.height - 1
        if not (0 <= x <= W1 and 0 <= y <= H1):
            return None
        if x == 0 and y == 0:
            return "global"      # empty position that holds the global config
        if (x in (0, W1)) and (y in (0, H1)):
            return None
        if x == self.ram_x and y in (0, H1):
            return None
        if x == 0:
            return "io_w"
        if x == W1:
            return "io_e"
        if y == 0:
            return "io_s"
        if y == H1:
            return "io_n"
        if x == self.ram_x:
            return "ram_lo" if (y - 1) % 2 == 0 else "ram_hi"
        return "logic"

    def routable(self, x, y):
        k = self.kind_at(x, y)
        return k is not None and k != "global"

    def io_order(self):
        """User I/O tiles, numbered counter-clockwise from the south-west."""
        W1, H1 = self.width - 1, self.height - 1
        order = []
        order += [(x, 0) for x in range(1, W1) if x != self.ram_x]
        order += [(W1, y) for y in range(1, H1)]
        order += [(x, H1) for x in range(W1 - 1, 0, -1) if x != self.ram_x]
        order += [(0, y) for y in range(H1 - 1, 0, -1)]
        return order

    def gclk_pins(self):
        order = self.io_order()
        g0 = order.index((0, self.rows // 2))
        g1 = order.index((self.width - 1, self.rows // 2 + 1))
        return g0, g1

    def geometry_word(self):
        return (self.width & 15) | ((self.height & 15) << 4) | (LCS << 8) | \
               ((self.ram_blocks & 15) << 12) | (ARCH_VERSION << 16) | \
               (WORDS_PER_TILE << 24)

    # ------------------------------------------------------------ wires
    def sgl(self, x, y, d, k):
        """Single wire driven by tile (x,y) travelling d, index k (or None)."""
        dx, dy = DELTA[d]
        tx, ty = x + dx, y + dy
        if not (self.routable(x, y) and self.routable(tx, ty)):
            return None
        # I/O tiles only drive inwards, and nothing drives along the edge ring
        if self._edge(x, y) and self._edge(tx, ty):
            return None
        return node(x, y, "s%s%d" % (d, k))

    def quad(self, x, y, d, k):
        dx, dy = DELTA[d]
        tx, ty = x + QLEN * dx, y + QLEN * dy
        if not (self.routable(x, y) and self.routable(tx, ty)):
            return None
        if self._edge(x, y) and self._edge(tx, ty):
            return None
        return node(x, y, "q%s%d" % (d, k))

    def _edge(self, x, y):
        return x in (0, self.width - 1) or y in (0, self.height - 1)

    def incoming_sgl(self, x, y, d, k):
        """Single arriving at (x,y) travelling d, index k."""
        dx, dy = DELTA[d]
        return self.sgl(x - dx, y - dy, d, k)

    def incoming_quad(self, x, y, d, k):
        dx, dy = DELTA[d]
        return self.quad(x - QLEN * dx, y - QLEN * dy, d, k)

    # ------------------------------------------------------------ build
    def build(self):
        for y in range(self.height):
            for x in range(self.width):
                k = self.kind_at(x, y)
                if k is None:
                    continue
                t = Tile(self, x, y, k)
                self.tiles[(x, y)] = t
        self.gnets = ["gclk0", "gclk1"]
        for t in self.tiles.values():
            getattr(self, "_build_" + t.kind.split("_")[0])(t)
            if t.kind != "global":
                self._build_switchbox(t)
            t.allocate()
        self.nodes = self._collect_nodes()
        self._check_uniform()

    def _check_uniform(self):
        """Every tile of a kind must be identical (one hardened tile each)."""
        ref = {}
        for t in self.tiles.values():
            sig = ([(f.name, f.bit, f.width) for f in t.fields],
                   [(m.name, m.dst_rel, m.bit, m.width, tuple(m.rel)) for m in t.muxes])
            r = ref.setdefault(t.kind, (t, sig))
            assert r[1] == sig, "tiles %s and %s differ" % (r[0].name, t.name)

    def kinds(self):
        """One representative tile per kind."""
        rep = {}
        for k in sorted(self.tiles):
            t = self.tiles[k]
            rep.setdefault(t.kind, t)
        return rep

    # ------------------------------------------------------------ relative names
    def resolve(self, t, rel):
        """Relative source name -> node name at tile t (NC if absent)."""
        if rel in (C0, C1, "gclk0", "gclk1"):
            return rel
        if rel.startswith("is") or rel.startswith("iq"):
            d, k = rel[2], int(rel[3:])
            n = (self.incoming_sgl if rel[1] == "s" else self.incoming_quad)(t.x, t.y, d, k)
            return n if n else NC
        return node(t.x, t.y, rel)

    def _mux(self, t, name, dst_rel, rels, pin=False):
        seen, uniq = set(), []
        for r in rels:                 # duplicates removed by relative name
            if r not in seen:
                seen.add(r)
                uniq.append(r)
        dst = node(t.x, t.y, dst_rel)
        if pin:
            t.inputs.append(dst)
        t.muxes.append(Mux(name, dst, [self.resolve(t, r) for r in uniq], uniq, dst_rel))

    def _input_rels(self, t, pin, local=()):
        """Sources of an input multiplexer for input pin number `pin`."""
        rels = [C0, C1]
        for d in ARRIVE[t.kind]:
            for m in range(4):
                rels.append("is%s%d" % (d, (pin + 2 * m) % NSGL))
        for d in ARRIVE[t.kind]:
            rels.append("iq%s%d" % (d, pin % NQUAD))
        return rels + list(local)

    def _build_global(self, t):
        t.field("gclk0_src", 2)    # 0 off, 1 pin, 2 clk_int
        t.field("gclk1_src", 2)

    def _build_logic(self, t):
        x, y = t.x, t.y
        for i in range(LCS):
            t.field("lc%d_init" % i, 16)
            t.field("lc%d_i3ci" % i, 1)
            t.field("lc%d_ffen" % i, 1)
            t.field("lc%d_srval" % i, 1)
            t.field("lc%d_srasync" % i, 1)
        t.field("clk_sel", 1)
        t.field("clk_inv", 1)
        t.field("cin_sel", 2)      # 0 const 0, 1 const 1, 2 CO of the tile below
        t.out_rel = ["o%d" % i for i in range(LCS)]
        t.outputs = [node(x, y, r) for r in t.out_rel]
        for i in range(LCS):
            for j in range(4):
                local = ["o%d" % i] + ["o%d" % ((i + j + 1 + 2 * m) % LCS) for m in range(4)]
                self._mux(t, "imux_lc%d_i%d" % (i, j), "lc%d_i%d" % (i, j),
                          self._input_rels(t, i + j, local), pin=True)
        for name, base in (("ce", 0), ("sr", 2)):
            rels = [C0, C1, "gclk0", "gclk1"] if name == "ce" else [C0, "gclk0", "gclk1"]
            for d in DIRS:
                for k in (base, base + 4):
                    rels.append("is%s%d" % (d, k))
            self._mux(t, "imux_" + name, name, rels, pin=True)

    def _build_io(self, t):
        t.field("ie", 1)
        t.field("pullup", 1)
        t.field("schmitt", 1)
        t.out_rel = ["i"]
        t.outputs = [node(t.x, t.y, "i")]
        for name in ("o", "oe"):
            rels = [C0, C1]
            for d in ARRIVE[t.kind]:
                rels += ["is%s%d" % (d, k) for k in range(NSGL)]
                rels += ["iq%s%d" % (d, k) for k in range(NQUAD)]
            self._mux(t, "imux_" + name, name, rels, pin=True)

    def _build_ram(self, t):
        if t.kind == "ram_lo":
            pins = ["addr%d" % i for i in range(9)] + ["we"]
            t.out_rel = ["do%d" % i for i in range(4)]
            t.field("clk_sel", 1)
            t.field("clk_inv", 1)
        else:
            pins = ["di%d" % i for i in range(8)] + ["en"]
            t.out_rel = ["do%d" % i for i in range(4, 8)]
        t.outputs = [node(t.x, t.y, r) for r in t.out_rel]
        for j, p in enumerate(pins):
            self._mux(t, "imux_" + p, p, self._input_rels(t, j), pin=True)

    def _build_switchbox(self, t):
        outs = t.out_rel
        no = len(outs)
        arrive = ARRIVE[t.kind]
        for d in LEAVE[t.kind]:
            for k in range(NSGL):
                rels = [C0]
                for e in (d, LEFT[d], RIGHT[d]):
                    if e not in arrive:
                        continue
                    rels += ["is%s%d" % (e, k), "is%s%d" % (e, (k + 3) % NSGL)]
                    rels.append("iq%s%d" % (e, k % NQUAD))
                rels += [outs[k % no], outs[(k + 4) % no]]
                self._mux(t, "sb_s%s%d" % (d, k), "s%s%d" % (d, k), rels)
            for k in range(NQUAD):
                rels = [C0]
                for e in (d, LEFT[d], RIGHT[d]):
                    if e in arrive:
                        rels.append("iq%s%d" % (e, k))
                if d in arrive:
                    rels += ["is%s%d" % (d, (k + 2 * m) % NSGL) for m in range(4)]
                rels += [outs[(k + 2 * m) % no] for m in range(4)]
                self._mux(t, "sb_q%s%d" % (d, k), "q%s%d" % (d, k), rels)

    def _collect_nodes(self):
        nodes = {C0: "const", C1: "const", NC: "const", "gclk0": "global", "gclk1": "global"}
        for t in self.tiles.values():
            for o in t.outputs:
                nodes[o] = "out"
            for m in t.muxes:
                nodes[m.dst] = "pin" if m.dst in t.inputs else "wire"
        for t in self.tiles.values():
            for m in t.muxes:
                for s in m.srcs:
                    assert s in nodes, "%s: source %s not driven" % (m.name, s)
        return nodes

    # ------------------------------------------------------------ config
    def word_addr(self, x, y, w):
        return (x << 8) | (y << 4) | w


def full():
    return Arch(4, 4, 8, True)


def by_name(name):
    """Named geometries: full (512 LUT4) and reduced ones for emulation."""
    return {
        "full": lambda: Arch(4, 4, 8, True),
        "r4x4": lambda: Arch(2, 2, 4, True),
        "r2x2": lambda: Arch(1, 1, 2, True),
    }[name]()


if __name__ == "__main__":
    import sys
    a = by_name(sys.argv[1] if len(sys.argv) > 1 else "full")
    kinds = {}
    for t in a.tiles.values():
        kinds.setdefault(t.kind, []).append(t.nbits)
    print("grid %d x %d, io %d, gclk pins IO%d IO%d, geometry 0x%08X" %
          (a.width, a.height, len(a.io_order()), *a.gclk_pins(), a.geometry_word()))
    for k, v in sorted(kinds.items()):
        print("%-8s %3d tiles, bits max %d" % (k, len(v), max(v)))
    nm = sum(len(t.muxes) for t in a.tiles.values())
    npip = sum(len(m.srcs) for t in a.tiles.values() for m in t.muxes)
    print("muxes %d, pips %d, nodes %d, config bits used %d" %
          (nm, npip, len(a.nodes), sum(t.nbits for t in a.tiles.values())))
