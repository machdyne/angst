# Zufall ASIC flow

RTL-to-GDS for the Zufall core with open-source tools. The
core is the production configuration of the gateware (no extra features);
only the ring oscillators are process specific (`rtl/prim/<pdk>/zufall_ro.v`).

```
make -f asic/Makefile synth    # Yosys, PDK standard cells
make -f asic/Makefile pnr      # OpenROAD: floorplan, power, place, CTS, route, STA
make -f asic/Makefile gds      # Magic: GDS
make -f asic/Makefile drc      # Magic DRC (full rule style)
make -f asic/Makefile lvs      # Magic extraction + Netgen LVS
make -f asic/Makefile all
```

Options: `PDK_NAME` (directory under the shared `../pdks/`, default `gf180mcu`),
`PDK_ROOT`, `CLK_PERIOD` (ns, default 20), tool paths `YOSYS`, `OPENROAD`,
`MAGIC`, `NETGEN`. Outputs go to `build/asic/`.

## What it produces

`zufall_asic`: the Zufall core as a hard macro with digital pins: `clk`, `rst_n`, `out`, `strobe`, `fault`, `scl`,
`sda_i`, `sda_oe`, power `VDD`/`VSS`.

| Step | Script | Notes |
|---|---|---|
| Synthesis | `scripts/synth.ys.in` | async-reset flops from the library; scan flops excluded |
| Place and route | `scripts/pnr.tcl` | 45 % utilization, tap/endcap cells, Metal1 rails + Metal4/Metal5 ring and straps, CTS for all three clocks, hold repair, fill |
| Timing | `scripts/zufall_asic.sdc` | clk 50 MHz; RO1/RO2 domains at 65 % of their typical period; loops broken at the NAND feedback |
| Oscillator frequency | `scripts/ro_freq.tcl` | STA estimate of each loop on the routed layout, per liberty corner |
| GDS / DRC / LVS | `scripts/gds.tcl`, `drc.tcl`, `extract.tcl`, `lvs.tcl` | Magic and Netgen with the PDK's decks |
| Picture | `scripts/render.py` | PNG of the metal layers (KLayout Python module) |

The ring-oscillator loops must leave the flow exactly as synthesized. The
OpenROAD build used here ignores do-not-touch in its resizer (it swapped all
inverters for clock inverters), so `pnr.tcl` restores the original cells after
each optimization step and checks the loops structurally (every stage driven
by the previous one, no inserted buffers).

## Results (GF180MCU, register map 7, 2026-12-13)

| | |
|---|---|
| Cells after synthesis | 762 (183 flip-flops, 108 oscillator cells), 23 028 µm² |
| Macro | **250.2 × 250.2 µm = 0.063 mm²**, 54 % utilization |
| Timing (typical, extracted parasitics) | clk slack +11.4 ns at 50 MHz; RO1 +4.6 ns; RO2 +4.2 ns; hold +0.8 ns |
| Routing | 0 detailed-route violations |
| DRC (Magic, full) | 0 errors on the register-map-6 core (2026-12-08; deck verified with an injected violation); not yet re-run for map 7 |
| LVS (Netgen) | circuits match uniquely on the register-map-6 core; not yet re-run for map 7 |
| Oscillators (STA estimate) | RO1 ~75 MHz, RO2 ~54 MHz typical; 39 / 28 MHz slow corner, 125 / 90 MHz fast corner |

Tools: Yosys 0.71 (YoWASP), OpenROAD (litex-hub build, March 2024), Magic
8.3.711 (built from source; the PDK needs >= 8.3.693), Netgen 1.5.272,
KLayout 0.30 Python module; PDK from open_pdks `b1b17d1`.

## Limitations

This flow takes the core through every step and checks the result, but the
macro is not ready for fabrication:

1. **Oscillator placement.** The placer puts RO1 and RO2 next to each other,
   the worst case for mutual injection locking. They need fixed placement in
   separate regions with guard space, as on the FPGA.
2. **Oscillator frequencies** are STA estimates; they need SPICE simulation
   of the extracted oscillators over corners (frequency and jitter).
3. **Power-on reset.** `rst_n` is an input; the GF180MCU open PDK has no POR
   cell.
4. **Pad ring** (I/O cells, ESD) and seal ring are not included.
5. **Sign-off checks** not run: the foundry KLayout DRC deck
   (`gf180mcu.drc`, needs KLayout with Ruby), antenna checks, metal density
   fill, multi-corner STA, and a gate-level simulation of the routed netlist.
6. The scripts are hand-written for the tool versions listed above; for
   fabrication, a maintained flow such as LibreLane is the better base.
