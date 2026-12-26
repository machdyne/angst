# Angst Einfall

**Draft.**

Einfall is a small microcontroller in the [Angst](../README.md) family of
long-lived silicon, built around Nudel, a digit-serial RV32EC core of our
own, with Angst Zufall on the same die. A general-purpose microcontroller;
its first use will be Sechs modules.

![Angst Einfall block diagram](doc/block-diagram.png)

## Why

The die keeps no firmware or data. Code and data live in an external SPI
F-RAM or EEPROM, are checked by CRC at every start and can always be
rewritten over the Sechs I2C interface, so nothing on the die wears out by
storing data. The aim is long service life and a design that is open and
auditable from RTL to GDS, not low cost.

## Overview

* **Nudel CPU:** RV32EC + Zicsr, digit-serial (bit-serial by default),
  machine-mode interrupts, WFI sleep, debug port. Runs Machdyne BASIC
  natively. See [doc/nudel.md](doc/nudel.md).
* **Memory:** 2 KB SRAM; code executes in place from an external SPI
  F-RAM, EEPROM or flash; programs can also be loaded into SRAM only.
* **No boot ROM:** after a boot window, hardware checks the image header
  and CRC before the CPU starts. The hardware is a minimal Sechs module
  whose programming mode is a hardware loader, always available (halt,
  single-step, registers, memory access, SPI pass-through), so the chip
  cannot be bricked. The rest of Sechs is left to firmware.
* **Boot chain:** the SPI memory holds pure user code, or optionally a
  bootloader in firmware that adds updates over UART and I2C.
* **Without external memory:** a master loads programs into SRAM over I2C
  and exchanges data through the Sechs program registers: an I2C
  coprocessor.
* **Peripherals:** UART with autobaud, PWM,
  I2C master and GPIO on the C/D pins, timer (mtime/mtimecmp, calibrated
  tick), always-on watchdog, CRC engine, SPI write protection, chip ID.
* **Angst Zufall** on the die as a peripheral (`zufall_engine` on the
  internal bus), with its own reset and LOW mode, so every chip can show
  its entropy.
* **Clock and reset:** internal ring oscillator, trimmed and calibrated at
  programming time; optional external clock; RESETN with an external RC.
* **Optional:** a small eFuse block for an ID or key, separate from the
  rest of the design.
* **Process:** GF180MCU, single 3.3 V supply; first parts on a wafer.space COB module; provisional package QFN-16 (5 x 5 mm).
* **Prototype:** ECP5 FPGA (first target: Machdyne Mozart ML1, LFE5U-45F).

## Status

* **Nudel CPU:** RTL complete and passing its tests (below) at every
  datapath width.
* **Draft datasheet** (`make datasheet`, revision 0.9): the specification
  the SoC RTL is written against: pinout, address map, boot, Sechs
  interface, programming mode (hardware loader), SPI memory and image
  format, F-RAM read endurance, sleeping, all peripheral registers, ECP5
  gateware.
* **SoC** (`rtl/soc`): bus, SRAM, SYS with sleep and clock divider, timer,
  watchdog, CRC, GPIO with pin functions, UART with autobaud, PWM, I2C
  master, Angst Zufall (`../zufall/rtl/core/zufall_engine.v`), minimal Sechs
  module with the hardware loader, boot (configuration, boot window, image
  check), SPI memory controller with execute-in-place. Passes its tests
  (`make sim-soc`): boot from F-RAM with 2- and 3-byte addresses, SRAM-only
  operation loaded over I2C, programming a blank F-RAM through the loader,
  debug access, sleeping without F-RAM reads; CRC, GPIO pulls and edges,
  PWM duty, UART wake in the boot window and autobaud, watchdog reset, the
  I2C master talking to the chip's own Sechs slave, Zufall words.
* **Machdyne BASIC** (`sw/basic`, draft target): runs in the SoC
  simulation from the F-RAM image with the UART and I2C consoles, files on
  the F-RAM after the image, REG on the program registers, and HALT/RUN
  from a master stopping the BASIC program (`SECHS.CTRL.SOFTCTL`). Needs
  the BASIC repository next to this one (or `BASIC_DIR`).
* **ECP5 gateware** (`fpga/`, `make ml1`): Mozart ML1, the SPI memory an
  F-RAM emulated in block RAM and preloaded with an image (default:
  Machdyne BASIC), console on the board's USB serial port; ML1 v1 and v2
  PCBs (`ML1_REV`). About 14 % of the LFE5U-45F; meets timing at 24 MHz
  with room. Tested in simulation (`fpga/mozart_ml1/tb_ml1.v`) and on a
  Mozart ML1 v1: boots from the emulated F-RAM and runs a test program on
  the UART (`fpga/test/hello.c`). The BASIC console wakes on hardware but
  does not yet take input there.

## Layout

```
rtl/nudel/       Nudel CPU: core, register file, RVC expander
rtl/soc/         SoC: top, Sechs module and loader, boot, SPI memory, SYS/timer,
                 WDT, CRC, GPIO, UART, PWM, I2C master, Zufall
sw/              einfall.h, start-up code, linker scripts (XIP and SRAM-only)
sw/basic/        Machdyne BASIC target (needs the BASIC repository)
sim/             test bench, test programs, test runner
sim/soc/         SoC test bench, SPI F-RAM model, test programs
fpga/            ECP5 gateware: block RAM F-RAM, Mozart ML1 top, pins (v1, v2),
                 test bench, hardware test program
sim/arch/        model header and linker script for the RISC-V architecture tests
asic/            GF180MCU trial: core block, SRAM macro wrapper, synthesis,
                 place and route (OpenROAD)
tools/           nudel_iss.py: reference model (instruction-set simulator);
                 einfall_image.py: SPI memory image builder;
                 einfall_drawdef.py: draws a placed layout
doc/             block diagram, Nudel description
doc/datasheet/   draft datasheet (LaTeX; logo from ../doc/latex/)
kicad/           KiCad symbol (QFN-16, provisional pinout)
```

## Building and testing

```
make lint                       # Verilator, every datapath width
make sim                        # debug port + test programs vs. reference model
make sim-soc                    # SoC: boot, SRAM-only, loader programming
make lint-soc                   # Verilator lint of the SoC
make ml1                        # Mozart ML1 bitstream (build/ml1/einfall_ml1.bit)
make sim-arch ARCH_TEST=<dir>   # plus riscv-arch-test (tag 3.9.1)
make nudel-size YOSYS=yowasp-yosys
make datasheet                  # build/angst-einfall-datasheet.pdf
make diagram                    # block diagram PDF/PNG
make -f asic/Makefile synth pnr # GF180MCU place and route (about 10 min)
```

Needs Icarus Verilog, Verilator, Python 3 and GCC for RISC-V
(`riscv64-unknown-elf-gcc`; on Debian/Ubuntu the package
`gcc-riscv64-unknown-elf`).

## ASIC trial (GF180MCU)

`asic/` places and routes the Einfall core block in the core area of the
wafer.space 0.5 x 0.5 slot (1052 x 1647 um = 1.73 mm²) with OpenROAD:
GF180MCU 7-track cells at 3.3 V, the 2 KB SRAM as four
`gf180mcu_fd_ip_sram__sram512x8m8wm1` macros (one per byte lane,
`asic/rtl/einfall_sram_gf180.v`), Zufall's two ring oscillators, W = 1.
`make -f asic/Makefile synth pnr` (needs `yowasp-yosys`, `openroad` and the
PDK, see `../pdks/gf180mcu`).

| | |
|---|---|
| Standard cells | 15,816 cells, 0.49 mm² (3,000 flip-flops) |
| SRAM | 4 x 0.21 mm² = 0.84 mm² |
| Core | 1.71 mm²; cells fill 56 % of the area left by the SRAM |
| Routing | global route 15 % of the routing resources, 0 overflow; detailed route 0 DRC violations |
| Timing (extracted parasitics) | 30 ns clock: +7.2 ns typical (f_max about 44 MHz), +15.8 ns fast; slow corner (125 °C, 3.0 V) about 22 MHz |

![Einfall on GF180MCU](doc/asic/einfall_gf180.png)

Not yet in the block: the trimmable system oscillator and its clock switch
(CLK is a pin here), hold repair at the slow corner, the padframe.

## Pinout (provisional, QFN-16, 5 x 5 mm)

| Pin | Name | Function |
|---|---|---|
| 1 | A | Sechs I2C SCL (slave) |
| 2 | B | Sechs I2C SDA (slave) |
| 3 | C | GPIO, UART, PWM, I2C master |
| 4 | D | GPIO, UART, PWM, I2C master |
| 5 | GND | ground (and exposed pad) |
| 6 | VDD | 3.3 V |
| 7 | MCS | SPI memory chip select |
| 8 | MSCK | SPI memory clock |
| 9 | MOSI | SPI memory data out |
| 10 | MISO | SPI memory data in |
| 11 | RESETN | reset, active low (external RC) |
| 12 | CLK | optional external clock |
| 13-16 | NC | not connected (reserved) |

The KiCad symbol `kicad/angst_einfall.kicad_sym` (LS-AE10AQ, KiCad 9) has
this pinout, with the exposed pad as pin 17.

## Pinout (wafer.space COB module)

The first parts are wire-bonded to a wafer.space 0.5 x 0.5 chip-on-board
module (Run 2 board `0p5x0p5-cob` in the wafer.space
`chip-on-board-wire-bonded-pcbs` repository) with a 70-pin 0.4 mm
mezzanine connector. Pin numbers are connector pins.

| Connector pin | Pad | Name |
|---|---|---|
| 6 | bidir_0 | A |
| 5 | bidir_1 | B |
| 4 | bidir_2 | C |
| 3 | bidir_3 | D |
| 2 | bidir_4 | MCS |
| 1 | bidir_5 | MSCK |
| 70 | bidir_6 | MOSI |
| 69 | bidir_7 | MISO |
| 7 | rst_n | RESETN |
| 8 | clk | CLK |
| 9, 11, 44, 46, 54 | VDD (I/O) | VDD, 3.3 V |
| 24 | VDD (core) | VDD, 3.3 V |
| 10, 18, 25, 45, 53, 61, shell | GND | GND |
| all others | | NC |

Use the wafer.space mezzanine symbol for carrier boards (part LS-AE10AC).
