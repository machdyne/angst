# First hardware test: Machdyne Winzig, 2026-12-13

Recorded when the device was still called Angst (now Angst Zufall); file
and tool names below are the current ones (the tool used was then
`tools/angst_capture.py`). VERSION 0x06 is the register map at the time.

| | |
|---|---|
| Board | Machdyne Winzig (iCE40LP384), bitstream from an MMOD |
| Gateware | `make bit BOARD=winzig` (production build, VERSION 0x06): 100 MHz oscillator / 2 = 50 MHz system clock, CONFIG 0x00 (N = 4096) |
| Capture | Machdyne Werkzeug, `tools/werkzeug/` firmware, `tools/zufall_capture.py cap 1000000` |
| Conditions | room temperature, USB supply, one board; I2C connected after the capture; CRESET not connected |
| Raw data | `raw.bin.xz` (`xz -dk raw.bin.xz`): 1 000 000 bits, one bit per byte; SHA-256 of `raw.bin` 768094a5e033d6160827f1d02b7770119cb4f8e7206f50e8bc927d837d5c8082 |

## Observations

* FAULT went low after configuration and stayed low through the capture:
  the startup tests passed and no health test fired (faults 0, no lost bits).
* Oscilloscope: STROBE a steady square wave, OUT changing irregularly on
  STROBE edges.
* Raw bit rate 17.30 kbit/s (Werkzeug, crystal time base), so
  **f_RO2 = 4096 × 17 298 = 70.85 MHz**; the timing-model estimate was about
  70 MHz. RO1 not measured yet (characterization build).
* I2C (Werkzeug software I2C, ~50 kHz, internal pull-ups), after the
  capture: `zufall_capture.py info` returned
  `ID=0x41 VERSION=0x06 STATUS=0xc1 CONFIG=0x00 FAULT=0 RATE=17298
  RO2_MHZ=70.85`: all registers read as specified, STATUS 0xC1 (healthy,
  ready, no alarm, no failure), and the same bit rate as during the
  capture.

## Statistics (`raw_stats.txt`, `tools/raw_stats.py`)

* P(1) = 0.4795: a bias of about 2 %, constant over the capture (100 blocks
  of 10 000 bits vary by the binomial amount). In an eRO the bias is the
  duty cycle of RO1 as seen by the capture flip-flop; it costs
  0.058 bit of min-entropy and is removed by the conditioner.
* No dependence found: P(1|0) = 0.4801, P(1|1) = 0.4788; largest
  autocorrelation |z| = 2.58 over 22 lags (1..16, 32..1024); run lengths
  match a biased IID source; 8-bit pattern chi-square 252.3 (255 degrees of
  freedom). Longest run 18 (repetition cutoff 81).

## NIST SP 800-90B (`ea_iid.txt`, `ea_non_iid.txt`)

SP800-90B_EntropyAssessment, commit 87c104d (2026-05-26), `ea_iid -v raw.bin 1`
and `ea_non_iid -v raw.bin 1`.

| Track | Result |
|---|---|
| IID tests (chi-square independence and goodness of fit, longest repeated substring, 19 permutation tests) | **all passed** |
| IID estimate (most common value) | **H = 0.938 bit per raw bit** |
| Non-IID estimators | MCV 0.938, collision 0.914, Markov 0.944, compression 0.819, t-tuple 0.910, LRS 0.994, MultiMCW 0.945, Lag 0.992, MultiMMC 0.939, LZ78Y 0.939; minimum **0.819** (compression) |

## What this does and does not show

It shows that the noise source runs on hardware at the predicted frequency,
that the health tests and output path work, and that one capture of the
production configuration is statistically indistinguishable from a slightly
biased IID source. It is **not** an entropy claim: statistical estimators
give an upper bound and cannot tell jitter-driven randomness from complex
deterministic behaviour. The health-test cutoffs stay at the placeholder
H = 0.5. Still to do: CLEAR and CONFIG writes over I2C, RO1 frequency (characterization build), H against the
accumulation time N (CONFIG.LOW), the restart test (1000 × 1000 bits, needs
CRESET), longer captures, temperature and supply variation, other boards,
and the jitter measurement and eRO model fit.
