# Angst Zufall

Zufall is an openly licensed, auditable ring-oscillator true random number
generator, part of [Angst](../README.md), Lone Semiconductor's family of
long-lived silicon (lonesemi.com; Lone Semiconductor is a division of Lone
Dynamics Corporation). It is designed both as a small stand-alone ASIC
(provisional packages SOP-8, DFN-8, QFN-12) and as IP for integration into
a larger chip, and the same RTL runs as gateware on the Lattice iCE40LP384,
for example as a physically independent second entropy source next to a
microcontroller. Until December 2026 it was called Angst; Angst is now the
name of the family.

**Datasheet:** [angst-zufall-datasheet.pdf](../../../releases/download/datasheet-main/angst-zufall-datasheet.pdf),
built from `main` on every push. It is the reference for pins, timing,
registers and usage. `make datasheet` builds it from `doc/datasheet/`
(`build/angst-zufall-datasheet.pdf`).

All commands below run in this directory (`zufall/`).

> **Status:** the RTL is complete, lint-clean, simulated with fault
> injection and fits the iCE40LP384. The ASIC uses exactly the gateware
> configuration, so every function of the device can be tested on the FPGA.
> **First hardware test passed** (Machdyne Winzig, 2026-12-13): RO2 runs at
> 70.9 MHz, 17.3 kbit/s, and 10^6 raw bits pass the NIST SP 800-90B IID
> tests with an estimate of 0.94 bit per raw bit (see
> [First hardware test](#first-hardware-test)). Statistical tests cannot
> show how much of that is real entropy; every device therefore has a
> jitter-measurement mode (CONFIG.LOW) from which the credited entropy is
> derived, see [Entropy assessment](#entropy-assessment). **No entropy claim
> is made yet:** until the assessment is published, the health-test cutoffs
> keep a placeholder min-entropy of H = 0.5 bit per raw bit.

## Interface

| Pin | Function |
|---|---|
| CLK | any frequency from 0.65 to 75 MHz (iCE40LP384), range set in CONFIG.FWIN; dedicated oscillator recommended, host clock (including RC and fractional-divider clocks) supported |
| OUT | raw random bit |
| STROBE | toggles once per released bit; sample OUT on any edge |
| FAULT | push-pull, active high; low only while bits may be used; **pull up on the host side** (an MCU's internal pull-up is fine) |
| SCL, SDA | I2C slave at 0x15 (provisional): status, CLEAR, configuration. f_SCL <= f_clk/16; START/STOP setup and hold >= 12 clocks (400 kHz needs f_clk >= 20 MHz) |

There is no buffer: OUT holds each bit until the next one (58 µs measured
on the LP384), so a pin-change interrupt, a
PIO state machine or polling all work, on any MCU. A missed edge only drops a
bit; a bit is never read twice.

Registers: `0x0` ID (0x41), `0x1` VERSION ({revision, register map}: 0x07
for the gateware), `0x2` STATUS (normal: 0xC1), `0x3` COMMAND (0x01 = CLEAR,
a functional reset), `0x4` CONFIG (reset 0x00; write, then CLEAR):

* bits 5:4 **FWIN**, system-clock range: 0 = 42–75 MHz, 1 = 10.5–42 MHz,
  2 = 2.6–10.5 MHz, 3 = 0.65–2.6 MHz (frequency-monitor window 8192, 2048,
  512, 128 clocks). The ranges overlap with a margin of about 1.65x, so any
  clock frequency works, including RC oscillators.
* bits 3:2 **DIV**, N = 4096 · 2^DIV RO2 periods per bit (only every
  2^DIV-th sample is used).
* bit 0 **LOW**, jitter-measurement mode: samples every 64 · 2^DIV RO2
  periods; FAULT is held high and OUT/STROBE carry every raw sample, also
  during alarms. Never for use. Needs f_clk >= f_RO2/8; CLEAR after leaving
  it.

All settings fail safe: a wrong FWIN gives C_FREQ, DIV only lengthens the
accumulation, and LOW holds FAULT high. None affects I2C, so a wrong value
can always be corrected.

## Architecture

```
 RO1 --+--> eRO sampler: RO1 sampled every N RO2 periods --> raw bits
 RO2 --+        |                                              |
       +--> frequency monitor (both ROs, system clock)         v
                                                        health tests
                                                        RCT, APT, periodicity
                          startup / sticky alarm / output gate <--+
                          OUT, STROBE, FAULT        I2C <-> registers
 CLK -> system clock for everything except the oscillators
```

* **Noise source:** elementary ring-oscillator TRNG (eRO), which has a
  published stochastic model (Baudet, Lubicz, Micolod, Tassiaux, "On the
  Security of Oscillator-Based Random Number Generators", Journal of
  Cryptology 24(2):398–425, 2011, doi:10.1007/s00145-010-9089-3).
* **Health tests:** NIST SP 800-90B repetition count and adaptive
  proportion, plus a rotating periodicity test (lags 2–9) that catches
  oscillator injection locking, which the two standard tests miss. A
  frequency monitor checks both oscillators against the system clock.
* **Startup:** CLEAR resets the tests and the monitor, so every startup
  decision is based on fresh samples only (at least 1024).
* **Clock-loss detector**, clocked by RO2: forces FAULT high if CLK stops.
* **I2C SDA hold:** an SDA change within 4 clocks after SCL falls is not
  taken as START or STOP, so slow SCL falling edges (up to 80 ns at 50 MHz)
  and masters with zero data hold time work (`sim/tb_i2c.v`).
* **Raw output:** no conditioning; the host extracts according to the
  assessed min-entropy (e.g. with a universal hash).

## FPGA builds

The production gateware is the device configuration. FPGA-only additions,
all selected when the bitstream is built:

* **Host clock** (`make bit CLKSRC=host`): clock from CLK_HOST instead of
  CLK.
* **Clock divider** (`make bit CLKDIV=2`, also 4 or 8): divides the board
  oscillator, for oscillators faster than 75 MHz.
* **Machdyne Winzig** (`make bit BOARD=winzig`): `syn/ice40/zufall_winzig.pcf`,
  Winzig's 100 MHz oscillator divided by 2. Signals on the 8-pin GPIO header
  (1 OUT, 2 STROBE, 3 FAULT, 4 SCL, 5 SDA, 7 GND); CLK_HOST on PMOD A2,
  TP1/TP2 (characterization build) on PMOD A9/A3. Add the FAULT and I2C
  pull-ups on the host side; leave GPIO5 and the LED unused (next to RO2).
* **Machdyne Zwölf LS20** (`make bit BOARD=ls20`): `syn/ice40/zufall_ls20.pcf`,
  48 MHz oscillator (FWIN = 0, no configuration needed). The module has four
  GPIOs: OUT on GPIOA, STROBE on GPIOD, FAULT on GPIOB, CLK_HOST on GPIOC.
  There is no I2C (SCL/SDA sit on unconnected pads with internal pull-ups);
  an alarm is cleared by reconfiguring the FPGA or power cycling.
* **Characterization build** (`make char`; load into SRAM only, never NVCM):
  the production build plus RO1/128 and RO2/128 on pins 18 and 20 (TP1/TP2
  in the datasheet) for direct frequency measurements, without the I2C SDA
  hold (to fit; lab use on a short bus). The entropy assessment itself does
  not need it: LOW mode is in every build.

## Results

| | |
|---|---|
| iCE40LP384 production build | **376 / 384 logic cells (98%)**, incl. 8 guard cells and LOW mode |
| iCE40LP384 characterization build | 369 / 384 (96%) |
| Placement robustness | 97 / 100 placer seeds route (default pinout) |
| Worst fmax over 100 seeds | system clock 86.8 MHz (specified up to 75); RO1 domain 184.2 MHz; RO2 domain 145.0 MHz |
| Oscillator frequencies (LP384) | RO2 **70.85 MHz measured** (Winzig, room temperature; estimate ~70); RO1 ~100 MHz estimated, not yet measured |
| Raw bit rate (N = 4096) | **17.3 kbit/s measured** |
| Core, generic gates | 180 flip-flops + ~1020 simple gates, about 2.1 kGE |
| GF180MCU macro (`asic/`) | 762 cells, 0.063 mm² (250 × 250 µm); timing and routing clean (DRC and LVS clean on the previous core, re-run pending) |
| Simulation | all scenarios pass in both builds, incl. FWIN, DIV, LOW (FAULT held high, samples during alarms), clock loss, I2C bus recovery, clock sweep 1–72 MHz; I2C timing test (slow SCL edges, START hold, 1–72 MHz) |

## First hardware test

Machdyne Winzig, production bitstream (`make bit BOARD=winzig`, 50 MHz,
N = 4096), 10^6 raw bits captured with a Machdyne Werkzeug
(`tools/werkzeug/`), room temperature, one board. Full record, raw data and
tool output: [`doc/measurements/2026-12-13-winzig/`](doc/measurements/2026-12-13-winzig/).

| | |
|---|---|
| Startup and health tests | FAULT low after startup, no alarm, no lost bits |
| I2C | ID 0x41, VERSION 0x06, STATUS 0xC1 (healthy, ready, no alarm), CONFIG 0x00 |
| RO2, bit rate | 70.85 MHz, 17.30 kbit/s |
| Bias | P(1) = 0.4795, stable over the capture (RO1 duty cycle at the capture flop) |
| Dependence | none found: Markov, autocorrelation (22 lags), run lengths, 8-bit patterns |
| NIST SP 800-90B, IID track | all IID tests passed; **H = 0.938 bit per raw bit** (MCV) |
| NIST SP 800-90B, non-IID track | minimum 0.819 (compression estimator); others 0.91–0.99 |

This shows that the design works on hardware and that one capture looks like
a slightly biased IID source. It is not an entropy claim: statistical
estimators give an upper bound and cannot separate jitter from complex
deterministic behaviour. That is what the LOW-mode measurement
([Entropy assessment](#entropy-assessment)) is for. This test used the
VERSION 0x06 gateware, before LOW mode was added to every build.

## Entropy assessment

Statistical tests on the output (NIST SP 800-90B, dieharder, ...) only
bound the entropy from above: oscillator drift, supply ripple or coupling
can produce bits that pass every test and are still predictable to an
adversary who knows or drives them. Zufall's credited entropy therefore
comes from the physical model of the source with its one decisive
parameter measured on the device itself, through its normal pins:

1. **Model.** In an eRO, the entropy of a bit is set by the thermal phase
   variance Q accumulated between samples (Baudet et al., J. Cryptology
   24(2), 2011). Thermal noise is the only credited source: independent
   from period to period and unpredictable to anyone. Flicker noise, drift,
   supply ripple and coupling are assumed known to the adversary. The
   credited figure is the average conditional min-entropy for an adversary
   who knows the exact oscillator phase at the previous sample.
2. **Measurement (CONFIG.LOW).** Every device can sample 64 RO2 periods
   apart. The RO1 phase then advances by a nearly fixed step plus a small
   random one, so successive samples are strongly correlated for any
   plausible jitter. `tools/jitter_fit.py` reconstructs the RO1 phase from
   the samples and computes the Hadamard variance of the time error, the
   standard frequency-stability statistic, in which offset and drift
   cancel. Its growth with time separates the noise: linear = thermal
   (credited), quadratic = flicker, constant = resolution and bounded
   deterministic jitter (neither credited). No test pins, probes or
   external time reference are needed; RO2 is the reference and the sampling
   flip-flop is the production one.
3. **Result.** Q and the credited H per raw bit for every DIV setting.
   Physics guarantees thermal noise in every transistor, so the result is a
   positive figure; small jitter means fewer credited bits per raw bit,
   which the host extractor accounts for, or a larger DIV.
4. **Checks.** The measurement is repeated on a quiet (battery) and a noisy
   supply and with injected tones (thermal noise is local and must not
   change; the lowest value is credited), over temperature and voltage, and
   compared with SP 800-90B estimates on production bits (which must not
   fall below the credited H). Restart tests, health-test cutoffs
   recomputed from the credited H.

The analysis is verified on synthetic sample streams with known thermal,
flicker, drift and resolver noise (`tools/jitter_fit.py --selftest`): the
thermal term is recovered within 25 % (on the low, safe side), flicker and
drift alone are not credited, and the measurable range spans below 1 ps to
above 200 ps of thermal jitter per RO2 period. With a Werkzeug:

```
tools/zufall_capture.py low 2000000 -o low.bin   # ~2 s, then CONFIG = 0 and CLEAR
tools/jitter_fit.py low.bin --n 64
```

The procedure is described in detail in the datasheet (section "Entropy
assessment and extraction"). The device assessment is in progress; no
entropy is credited until it is published.

## iCE40LP384 pinout (QN32)

| Pin | Pad | Signal |
|---|---|---|
| 19 | IOR_35_GBIN3 | CLK (dedicated oscillator) |
| 6 | IOL_4B_GBIN7 | CLK_HOST (optional host clock, `make bit CLKSRC=host`) |
| 1 | IOL_2B | STROBE |
| 2 | IOL_2A | OUT |
| 7 | IOL_5B | FAULT |
| 5 | IOL_4A | SCL |
| 8 | IOL_5A_GBIN6 | SDA |
| 18 | IOR_34 | TP1: RO1/128 in the characterization build, low otherwise |
| 20 | IOR_36_GBIN2 | TP2: RO2/128 in the characterization build, low otherwise |

`syn/ice40/zufall_lp384_qn32.pcf` is authoritative; the datasheet's pin table
and figure are generated from it (`tools/pcf2tex.py`). Leave pins 26 and 27
unused (next to RO2); pins 12–15 are the configuration SPI. Pin names follow
the ICE40LP384-SG32 pin list; cross-check them against Lattice's pinout file
when designing a board.

The oscillators have fixed placement (`syn/ice40/place.ys`, generated by
`tools/gen_place.py`): RO1 in tile X1/Y1, RO2 in X6/Y8, each tile completed
with inert guard cells so that no system-clock logic sits next to an
oscillator. Changing the placement changes the noise source.

## ASIC flow

`asic/` takes the core through an open-source RTL-to-GDS flow (Yosys,
OpenROAD, Magic, Netgen) for a PDK in the shared `../pdks/` (currently
GF180MCU); see
`asic/README.md`.

```
make -f asic/Makefile all       # synth, pnr, gds, drc, lvs (PDK installed)
```

Design rules that keep the core portable:

* `rtl/core/` is plain Verilog-2005: async-assert / sync-deassert resets,
  explicit synchronizers, no vendor primitives, no initial values, no
  latches, no tri-states.
* Technology-specific parts are only in `rtl/prim/<tech>/` and the top
  levels (ring oscillator, guard cells, POR, pads).
* `REV` (VERSION[7:4]) distinguishes the gateware (0) from silicon revisions.
* STA: RO1 → capture flop and `ero_bit` → system clock are intentionally
  asynchronous (false path / max-delay).

## Repository layout

```
rtl/core/          technology-independent core (engine + I2C slave), clock-loss detector
rtl/prim/generic/  synchronizers, reset bridge
rtl/prim/ice40/    ring oscillator, guard cells (iCE40 primitives)
rtl/prim/gf180mcu/ ring oscillator from GF180MCU standard cells (ASIC)
rtl/prim/sim/      behavioural ring oscillator with jitter and fault injection
rtl/top/           iCE40 top level
syn/ice40/         synthesis script, fixed placement, pin files
sim/               self-checking testbenches (core with I2C master, I2C timing)
doc/datasheet/     LaTeX datasheet (logo and assets: ../doc/latex/)
doc/measurements/  hardware test records with raw data
tools/             cutoff calculator, placement generator, seed sweep,
                   pin-table generator for the datasheet, capture host tool,
                   raw-data statistics, jitter measurement (jitter_fit.py)
tools/werkzeug/    capture firmware for the Machdyne Werkzeug (RP2040)
asic/              ASIC top level and RTL-to-GDS flow (PDK settings: ../pdks/)
kicad/             KiCad symbols (SOP-8, DFN-8, QFN-12; provisional pinouts)
```

The KiCad symbol library `kicad/angst_zufall.kicad_sym` (KiCad 9) has one
symbol per package: LS-AZ10AS (SOP-8), LS-AZ10AD (DFN-8, exposed pad as
pin 9) and LS-AZ10AQ (QFN-12, exposed pad as pin 13). Pinouts and
footprints are provisional, as in the datasheet.

## Building

```
make lint             # verilator -Wall on the core
make sim              # core testbench (both builds) and I2C timing test
make bit              # LP384 bitstream -> build/zufall_lp384.bin
make bit CLKSRC=host  # test bitstream clocked from CLK_HOST
make bit BOARD=winzig # Machdyne Winzig (100 MHz / 2, 8-pin GPIO header)
make bit BOARD=ls20   # Machdyne Zwölf LS20 (48 MHz, no I2C)
make char             # characterization bitstream (SRAM only, never NVCM)
make seeds            # 100-seed placement / timing sweep
make asic-estimate    # generic gate count of the core
make datasheet        # build/angst-zufall-datasheet.pdf
```

Tools: Yosys, nextpnr-ice40, icepack, Icarus Verilog, Verilator, and
latexmk with a TeX Live that has TikZ, tikz-timing and draftwatermark. With
YoWASP use
`make YOSYS=yowasp-yosys NEXTPNR=yowasp-nextpnr-ice40 ICEPACK=yowasp-icepack`.
Tested with Yosys 0.71 and nextpnr 0.11.1.

## Capturing raw bits

`tools/werkzeug/` is capture firmware for the Machdyne Werkzeug (RP2040) and
`tools/zufall_capture.py` the host tool: raw bits, FAULT monitoring, register
access and restart captures, written in the input format of the NIST
SP 800-90B tools. See `tools/werkzeug/README.md`. `tools/raw_stats.py` gives
quick statistics of a capture (bias, dependence, runs) before the NIST tools.

## Standards goals

Met by design and shown without paid laboratory testing (open RTL, published
raw data, NIST's open-source entropy-assessment tool): NIST SP 800-90B, the
BSI AIS 20/31 v3.0 reference (PTG.2-style criteria), the I2C-bus
specification (standard and fast mode), reproducible gateware, open-source
hardware. No certification is claimed. See the datasheet, section
"Standards and compliance goals".

## Integration as IP

`rtl/core/zufall_core.v` is technology independent; a stand-alone device
adds two ring oscillators and the pads. The core is `zufall_engine.v`
(everything except the I2C slave, with a parallel register port) plus
`zufall_i2c.v`. A larger chip can instantiate either: `zufall_core` with
OUT, STROBE, FAULT and the I2C slave connected internally, or
`zufall_engine` with the registers on its own bus. Register map, health
tests and LOW mode are unchanged in both.
Requirements (fixed oscillator placement, own reset, FAULT honoured,
entropy assessment repeated on the new silicon) are in the datasheet,
section "Integration as IP".

## License

Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
Released under the Lone Dynamics Open License (LDOL); see
[`LICENSE.md`](../LICENSE.md). See the [family README](../README.md) for the
note on LLM-generated code.
