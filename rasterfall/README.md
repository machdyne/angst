# Angst Rasterfall

An open FPGA: 512 LUT4 (8 x 8 tiles of 8 cells), up to 4 RAM blocks of
512 x 8, 32 user I/O, 2 global clocks, a documented bitstream and an open
toolchain. Configuration lives in external SPI memory and is CRC-checked,
read back and repaired in the background. Part of Angst, Lone
Semiconductor's family of long-lived silicon.

Status: **draft datasheet rev. 0.5 (the specification); toolchain with
carry chains, RAM blocks, tri-state pins and a timing estimate; GF180MCU
trials.** The fabric RTL is generated, and nine test designs pass the whole
flow (synthesis, place and route, image, load through the configuration
port) in simulation, seven of them also in bounded formal equivalence
checks. **First hardware result (2026-12-22, Mozart ML1 v1):** the r2x2
fabric was loaded over UART, read back with a matching CFGCRC, enabled,
and the `blink` counter ran at the expected 11.4 Hz (read with `--watch`).
GF180MCU: the full fabric with latch configuration rows fits a 3.25 x 3.15
mm block (wafer.space 1x1 core 12.92 mm²), a quarter-size fabric is fully
routed with no design-rule violations, typical designs about 35-70 MHz
(preliminary).

## Layout

```
gen/arch.py               architecture description (single source of truth)
gen/rasterfall_gen.py     generator: tile modules (--cells std|custom), grid, fabric
rtl/prims/rf_prims.v      hand-written primitives: mux, logic cell
rtl/prims/rf_ram.v        RAM block (behavioural; asic/rf_ram_gf180.v on GF180MCU)
rtl/prims/rfc_models.v    custom cells: configuration bit row, transmission-gate mux
rtl/emu/rasterfall_uart.v UART bridge for emulation build A
syn/                      Yosys script, techmap and user primitives (RF_*)
syn/ecp5/                 emulation top for ECP5, board files
tools/rf_pnr.py           pack, place, route, image (.bin, .cfg.hex, .ram.hex, .bits.v)
tools/rf_timing.py        timing estimate of the routed design (rf_pnr report)
tools/rf_check_io.py      I/O option bits vs. pcf (make test-pcf)
tools/rf_mktb.py          test bench: image vs. original design
tools/rf_mkbaked.py       fabric with the image as constants (build B, formal)
tools/rf_equiv.sh         bounded formal equivalence (Yosys SAT)
tools/rf_cells_equiv.sh   std = custom proof for every tile kind
tools/rasterfall_load.py  host loader for build A (pyserial)
sim/                      configuration-port test, test designs, build A test
asic/                     GF180MCU trials: tile/fabric P&R, timing, RAM wrapper, latch rows
doc/datasheet/            draft datasheet = specification
```

Geometries: `full` (512 LUT4, 32 I/O), `r4x4` (128 LUT4, 16 I/O, for
emulation build A), `r2x2` (32 LUT4, 8 I/O).

## Building and testing

Needs Yosys, Icarus Verilog, Python 3; for ECP5 builds nextpnr-ecp5 and
ecppack.

    make rtl            # generate the fabric RTL
    make test           # all tests (takes a few minutes)
    make datasheet

A design by hand:

    yosys -p "read_verilog my.v; hierarchy -top my; script syn/synth_rasterfall.ys; write_json my.json"
    python3 tools/rf_pnr.py --geom full --json my.json --top my --pcf my.pcf --out my
    # -> my.bin (image), my.rpt (report)

Pin constraints: `set_io [-pullup yes|no] [-schmitt yes|no] <port>[<bit>]
IO<n>` (the options set the I/O tile's pull-up and Schmitt-trigger bits;
`make test-pcf` checks them). Design clocks must be on a
GCLK pin (full: IO28 = GCLK0, IO12 = GCLK1); rf_pnr places them there if
unconstrained.

Carry chains: Yosys maps adders, subtractors and comparators of 3 bits or
more to RF_CARRY + sum LUT pairs (`syn/rf_arith.v`); rf_pnr packs each chain
into consecutive cells from cell 0 of a tile up the column (operands on
pins I1/I2, carry into I3), adds an injection cell for a carry-in signal
and an output cell for a carry-out used by logic, and moves chains as
blocks during placement. Test designs `addsub`, `count24` and `add12`
(chain across a tile boundary, proven for every input value). A 24-bit
counter's critical path: 8 LUT levels without carry (~70 ns typical), 1
LUT level + 23 carry steps with it (~27 ns).

RAM blocks: Yosys maps memories (up to 512 x 8, one read/write port) to
RF_RAM512X8 with `memory_libmap` (`syn/rf_brams.txt`, `syn/rf_brams_map.v`);
rf_pnr places them on the four RAM blocks and writes their initial
contents as image records after the tile words (`.ram.hex` for the test
benches; `RF_RAMINIT` in `.bits.v` for baked builds). The loader sets
CONTROL.RAMCFG for those records. Test designs `ram16` (proven formally,
12 cycles) and `ramtest` (all 512 words, simulation only: too large for
the bounded proof).

Formal checks: registers without an initial value in the original design
(undefined there, so any fabric value is allowed) start at 0 on both
sides; memories are mapped to registers. Test benches treat an undefined
reference output bit as don't-care.

Timing: rf_pnr ends its report (`.rpt`) with a timing estimate of the
routed design (`tools/rf_timing.py`): worst register-to-register path and
f_max, worst input-to-output path, at the typical and slow corners, with
the critical path. The delays are the per-arc numbers measured on the
routed GF180MCU tile (pads not included; RAM block delays assumed). Example:
count24 register to register 32.7 / 66.3 ns, f_max 31 / 15 MHz, critical
path FF -> carry chain (23 cells) -> FF. rf_pnr output is reproducible
(same input and seed, same image).

Bidirectional pins: `inout` ports with tri-state drivers (`assign pin = oe
? d : 1'bz;`, open drain as `assign sda = low ? 1'b0 : 1'bz;`) map to
RF_TBUF (Yosys `tribuf`); rf_pnr routes the data and enable to the I/O
tile's O and OE, and the pin's input to the logic that reads it. Only
top-level pins can be tri-state. Test design `tristate` (simulation with a
modelled bus: weak pull-up, random external driver; the bounded proof does
not take inout pins).

Not yet supported by the toolchain: global buffers from logic,
timing-driven placement.

## Timing (preliminary)

`asic/sta_tile.sh build/asic/logic_latch_u70` (after `DROUTE=1
asic/run_tile.sh logic 70 latch`) times a routed logic tile with extracted
wire parasitics at the typical and slow corners. `asic/sta_arcs.py` builds
one real configuration per path class from `gen/arch.py` and holds it on
the configuration latches, so only the arcs that configuration enables are
timed. Typical / slow: single hop 1.8 / 3.7 ns, quad hop (four tiles) 2.8
/ 5.5 ns, wire -> LUT -> wire 8.7 / 17.6 ns, clock -> wire 5.6 / 11.2 ns,
flip-flop -> LUT -> flip-flop in one tile 7.9 / 16.0 ns, 8-cell carry 6.3 /
12.8 ns; typical designs about 35-70 MHz. The tile flow loads tile outputs
with the inter-tile wires so they get proper drivers (+0.7 % area). Table
in the datasheet, section "Switching characteristics". Experiment: a
fanout limit of 20 instead of 10 in the tile flow (`RF_FANOUT=20`) gives
3.5 % less area and mixed delays (clock -> wire 4.9 ns, single hop 2.2 ns,
typical path about 2 % faster); the default stays 10.

## Package and COB module

The first silicon would be tested on the wafer.space chip-on-board module
for the 1x1 slot (70-pin 0.4 mm mezzanine connector). The datasheet
(section "COB module") gives the full pinout: IO0-IO15 on die pads 0-16,
IO16-IO31 on pads 37-53, configuration (MCS, MSCK, MOSI, MISO), I2C (SCL,
SDA), RESETN and DONE on pads 19-29, 16 pads reserved. A packaged part
would be QFN-56, 8x8 mm (proposed): the 3.93 x 5.12 mm die sets the body
size, not the logic.

## ASIC trial (GF180MCU)

`asic/` places and routes single tiles with OpenROAD against the GF180MCU
7-track library (open_pdks `gf180mcuC`): `make asic-tile KIND=logic
UTIL=80 DROUTE=1` (needs `yosys`, `openroad` and `PDK_ROOT`). Results
(standard-cell option, configuration bits as flip-flops, 2026-12-23):

| Tile | Cells | Core | Density | Detailed route |
|---|---|---|---|---|
| logic (8 LUT4) | 2,835 | 359 x 357 um | 83 % | 0 violations |
| logic (8 LUT4) | 2,835 | 335 x 333 um | 94 % | 0 violations |
| ram_lo / ram_hi (without SRAM) | ~1,290 | 218 x 216 um | 91 % | 0 violations |

Full fabric, flat (`asic/run_fabric.sh place 3400 3300`; about 30 min):
207,830 cells, 8.09 mm² standard cells + 0.84 mm² SRAM (4 x sram512x8,
`asic/rf_ram_gf180.v`) in a 3.4 x 3.3 mm block (core 11.06 mm²), 80 %
density, power grid (M1 rails, M4/M5 straps) and configuration clock tree
(33,891 sinks); global routing 0 overflow (M2 56 %, M3 54 %, M4 16 %, M5
23 %). Detailed routing of the full fabric needs more than 8 GB (it ran
out of memory here at ~6 GB); expect ~13 GB peak.

![r4x4 routed](doc/asic/rasterfall_r4x4_gf180.png)

r4x4 fabric (16 logic tiles, 2 RAM blocks, 16 I/O; `GEOM=r4x4
asic/run_fabric.sh place 1820 1820`, then `droute`): 56,281 cells, 2.16 mm²
std + 0.42 mm² SRAM in 1.82 x 1.82 mm, 78 % density, power grid + clock
tree, **fully detail-routed: 56,234 nets, 0 DRC violations** (7 min, 3.2
GB peak, 2 threads). Flat placement clusters each tile but not in grid
order; a per-tile floorplan will be needed for uniform timing.

Tile runs: no power grid (30 % of routing tracks held back for it). The I/O and
global tiles are pin-limited on their own and are budgeted from synthesis.
Each RAM block maps to one `gf180mcu_fd_ip_sram__sram512x8m8wm1`
(432 x 485 um), wrapped by `asic/rf_ram_gf180.v`: a configuration word is
written as four bytes and read in five clocks; the block holds
`cfg_ready` low meanwhile (`rtl/prims/rf_ram.v` is the one-clock
behavioural version). `make test-cfg-asic` runs the configuration test
with the wrapper and a model of the macro (`asic/sim/`).

## Cell options

Every tile of a kind is identical (architecture version 2), and the
generator emits one module per tile kind with its own configuration
storage, in two implementations with the same bitstream:

* `std`: standard-cell flip-flops/latches and multiplexers (default);
* `custom`: our own cells, rows of configuration bit cells read through bit
  lines and transmission-gate multiplexers (`rtl/prims/rfc_models.v`, models
  until the GF180MCU cells exist).

On GF180MCU a custom row can already be built from standard cells:
`asic/rfc_cfgrow_latch.v` (one latch per bit, word line gated to the low
clock phase; the fabric registers tile writes and adds one recovery clock
after each, so the row's data is stable while it is open). Logic tile
86,800 um² of cells instead of 105,600 (-18 %), routed with 0 violations
at 89 % density (`asic/run_tile.sh logic 70 latch`); `make test-latch`
runs the configuration and design tests with it. Full fabric with latch
rows (`ASIC_CELLS=latch asic/run_fabric.sh place 3250 3150`): 7.27 mm²
std cells after buffering (8.09 with flip-flops), 3.25 x 3.15 mm block
(core 10.09 mm²) at 79 %, global routing 0 overflow, configuration clock
tree 1,221 sinks instead of 33,891. r4x4 with latch rows: 1.74 x 1.74 mm,
fully routed, 0 violations, all 70,562 nets.

`make test CELLS=custom` runs every test on the custom version;
`make test-cells` proves both equivalent, tile kind by tile kind
(`tools/rf_cells_equiv.sh`, Yosys equiv passes; matching signal by signal
also handles the combinational loops a configuration can create).

## Hardware test (emulation build A, r2x2)

**Machdyne Mozart ML1/ML2 (LFE5U-45F)** needs no wiring: the module's
UART is bridged to USB by the carrier's RP2040 (`/dev/ttyACM0`, baud rate
set by the host), and every fabric I/O reads 1 (as if pulled up). Check the
revision and use the machboot firmware that matches the module:

| Module | UART | LED | `BOARD=` |
|---|---|---|---|
| ML1 v1 | B3 / A2 | none | `mozart_ml1v1` |
| ML1 v2 | B4 / C4 | P1 | `mozart_ml1` |
| ML2 | B3 / A2 | T4 | `mozart_ml2` |

    make ecp5-a BOARD=mozart_ml1v1
    openFPGALoader -c dirtyJtag build/ecp5/rasterfall_a_mozart_ml1v1.bit
    python3 tools/rasterfall_load.py --port /dev/ttyACM0 --id
    python3 tools/rasterfall_load.py --port /dev/ttyACM0 build/ecp5/blink_r2x2.bin --watch 3

The gateware sends "RF!" lines until it receives its first byte (a sign
that it runs); the loader skips them and the machboot supervisor's log.
Expected: `--id` prints ID 0x4C534152 and GEOMETRY 0x10021845; loading
prints "readback and CFGCRC OK, fabric enabled"; `--watch 3` then prints
the fabric outputs every 0.1 s, and IO3..IO0 count at 11.4 Hz (48 MHz /
2^22). On boards with an LED, it blinks with counter bit q[1]. `--disable`
turns the fabric off.

Other boards:

Boards: Machdyne Lakritz (LFE5U-25F) or Schoko (LFE5U-45F); pins from
machdyne/zeitlos. Needs a 3.3 V USB-UART adapter on PMOD A:
PMOD A pin 2 = FPGA TX (to the adapter's RX), pin 3 = FPGA RX (from the
adapter's TX), GND to a PMOD GND pin. 115200 baud.

    make ecp5-a BOARD=lakritz      # or schoko; also builds build/ecp5/blink_r2x2.bin
    openFPGALoader -b <board> build/ecp5/rasterfall_a_lakritz.bit   (or your usual loader)
    python3 tools/rasterfall_load.py --port /dev/ttyUSB0 --id
    python3 tools/rasterfall_load.py --port /dev/ttyUSB0 build/ecp5/blink_r2x2.bin

Expected: `--id` prints ID 0x4C534152 and GEOMETRY 0x10021845; loading
prints "readback and CFGCRC OK, fabric enabled". Then the LEDs blink:
Schoko R/G/B = q[1]/q[2]/q[3] (about 2.9, 1.4 and 0.7 Hz), Lakritz LED_B
= q[1]. Pulling fabric I/O 4 (`en`; Schoko PMOD B pin 7, Lakritz PMOD A
pin 9) to GND stops the counter. `--disable` turns the fabric off (LEDs
stop, outputs float). The fabric clock is the 48 MHz board clock / 2^22.

## Fabric explorer

    make explorer      # build/explorer/: open index.html through a local web server

An interactive page with every tile, multiplexer, connection and
configuration bit, and the placement and routing of the test designs.

## Part numbers (preliminary)

LS-AR10 (device), LS-AR10-25F / LS-AR10-45F (ECP5 emulation gateware).

## License

Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
Released under the Lone Dynamics Open License (LDOL); see `../LICENSE.md`.
