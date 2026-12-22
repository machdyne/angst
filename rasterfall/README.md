# Angst Rasterfall

An open FPGA: 512 LUT4 (8 x 8 tiles of 8 cells), up to 4 RAM blocks of
512 x 8, 32 user I/O, 2 global clocks, a documented bitstream and an open
toolchain. Configuration lives in external SPI memory and is CRC-checked,
read back and repaired in the background. Part of Angst, Lone
Semiconductor's family of long-lived silicon.

Status: **draft datasheet rev. 0.2 (the specification); first
implementation.** The fabric RTL is generated, and test designs pass the
whole flow (synthesis, place and route, image, load through the
configuration port) in simulation and in bounded formal equivalence checks.
**First hardware result (2026-12-22, Mozart ML1 v1):** the r2x2 fabric
was loaded over UART, read back with a matching CFGCRC, enabled, and the
`blink` counter ran at the expected 11.4 Hz (read with `--watch`).

## Layout

```
gen/arch.py               architecture description (single source of truth)
gen/rasterfall_gen.py     generator: fabric RTL for a geometry
rtl/prims/rf_prims.v      hand-written primitives: mux, logic cell, RAM
rtl/emu/rasterfall_uart.v UART bridge for emulation build A
syn/                      Yosys script, techmap and user primitives (RF_*)
syn/ecp5/                 emulation top for ECP5, board files
tools/rf_pnr.py           pack, place, route, image (.bin, .cfg.hex, .bits.v)
tools/rf_mktb.py          test bench: image vs. original design
tools/rf_mkbaked.py       fabric with the image as constants (build B, formal)
tools/rf_equiv.sh         bounded formal equivalence (Yosys SAT)
tools/rasterfall_load.py  host loader for build A (pyserial)
sim/                      configuration-port test, test designs, build A test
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

Pin constraints: `set_io <port>[<bit>] IO<n>`. Design clocks must be on a
GCLK pin (full: IO28 = GCLK0, IO12 = GCLK1); rf_pnr places them there if
unconstrained.

Not yet supported by the toolchain: carry-chain inference, RAM blocks
(both are in the fabric RTL), timing analysis.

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
Expected: `--id` prints ID 0x4C534152 and GEOMETRY 0x10011845; loading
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

Expected: `--id` prints ID 0x4C534152 and GEOMETRY 0x10011845; loading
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
