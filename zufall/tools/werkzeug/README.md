# Zufall capture firmware for the Machdyne Werkzeug

Captures the raw Zufall bit stream with an RP2040 (Machdyne Werkzeug): a PIO
state machine samples OUT on every STROBE edge, FAULT is monitored during
the capture, and the registers are reachable over I2C. The host side is
`tools/zufall_capture.py` (Linux, Python standard library only).

## Wiring

Straight across from the Winzig 8-pin GPIO header (J2) to the Werkzeug IO
header; power both boards separately and connect the grounds.

| Werkzeug IO pin | RP2040 | Zufall | Winzig J2 pin |
|---|---|---|---|
| 1 | GPIO0 | OUT | 1 |
| 2 | GPIO1 | STROBE | 2 |
| 3 | GPIO2 | FAULT (internal pull-up) | 3 |
| 4 | GPIO3 | SCL (software I2C, internal pull-up) | 4 |
| 5 | GPIO4 | SDA (software I2C, internal pull-up) | 5 |
| 6 | GPIO5 | CRESET, optional (restart test) | CRESET pad (TP1, back) |
| 9 | GND | GND | 7 |

The red LED shows FAULT; the green LED is on during a capture.

## Build and install

```
export PICO_SDK_PATH=/path/to/pico-sdk     # tested with SDK 2.1.1
mkdir build && cd build && cmake .. && make
```

Hold BOOT, press RESET, and copy `zufall_werkzeug.uf2` to the RPI-RP2 drive.

## Use

```
tools/zufall_capture.py info                         # registers, FAULT, bit rate, f_RO2
tools/zufall_capture.py cap 1000000 -o raw.bin       # 1e6 bits, one bit per byte
tools/zufall_capture.py restart 1000 1000 -o rst.bin # 1000 restarts x 1000 bits
tools/zufall_capture.py low 2000000 -o low.bin       # jitter measurement (LOW mode)
tools/jitter_fit.py low.bin --n 64                  # thermal jitter, credited entropy
```

`low` needs I2C. It sets CONFIG.LOW, captures (about 1.1 Msample/s on the
LP384, about 2 s), then writes CONFIG = 0 and CLEAR. If the capture reports
an overflow (USB not keeping up), use `--div 1` (half the rate, samples 128
RO2 periods apart) and `--n 128` for the analysis.

`raw.bin` and `rst.bin` are in the input format of the NIST SP 800-90B tools
(`ea_non_iid -v raw.bin 1`, `ea_restart -v rst.bin 1`). `--packed` writes
8 bits per byte instead. A capture exits with an error if FAULT rose, bits
were lost (overflow) or the stream stopped (timeout).

The restart test pulses CRESET, waits until FAULT goes low (configuration
and startup tests done) and records the first bits released after each
restart.

The serial protocol is described at the top of `main.c`.
