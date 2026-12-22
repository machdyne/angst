# Angst

Angst is a family of long-lived, openly licensed silicon by [Lone Semiconductor](https://lonesemi.com/). Every member is published in full (RTL, test benches, FPGA gateware, datasheet), runs as gateware on an FPGA before it exists as silicon, and is built with open-source tools from RTL to GDS.

| Member | What | Directory | Datasheet | Status |
|---|---|---|---|---|
| **Angst Zufall** | open ring-oscillator true random number generator, as a stand-alone device or as IP | [`zufall/`](zufall/) | [PDF](../../releases/download/datasheet-main/angst-zufall-datasheet.pdf) | gateware for the iCE40LP384, tested on hardware; ASIC under evaluation |
| **Angst Einfall** | long-life microcontroller: our own RISC-V core (Nudel, RV32EC), firmware and data in external SPI F-RAM or EEPROM, loader and Sechs interface in hardware, Zufall on the die | [`einfall/`](einfall/) | [PDF](../../releases/download/datasheet-main/angst-einfall-datasheet.pdf) (draft) | in development |
| **Angst Rasterfall** | open FPGA: a small fabric of 4-input LUTs with a documented bitstream, our own generator and place-and-route, configuration in external memory with CRC and readback | [`rasterfall/`](rasterfall/) | [PDF](../../releases/download/datasheet-main/angst-rasterfall-datasheet.pdf) (draft) | fabric RTL generated and verified in simulation and with formal equivalence checks; emulation gateware tested on hardware (ECP5) |

More members may follow. Zufall was called Angst until December 2026; the
name now stands for the family.

## Principles

* **Same RTL on the FPGA and in silicon.** Each member is proven as gateware
  first; the silicon uses the same configuration. Rasterfall, itself an
  FPGA, is proven as an emulation of its fabric on a larger FPGA.
* **IP or stand-alone.** Members are designed so that they can be built as
  a device of their own (with the pinout in their datasheet) or integrated
  into a larger chip.
* **Open tools only:** Yosys, nextpnr, Icarus Verilog, Verilator for the
  FPGA builds; Yosys, OpenROAD, Magic, Netgen with an open PDK for the ASIC
  flows.
* **Long service life by design:** no rewritable non-volatile memory on the
  dies (firmware, data and FPGA configuration live in external memory that
  can be read, checked and replaced), fail-safe behaviour, conservative
  design rules.

## Repository layout

```
zufall/            Angst Zufall: RTL, simulation, FPGA and ASIC builds, tools,
                   datasheet, measurements (see zufall/README.md)
einfall/           Angst Einfall: Nudel CPU, SoC RTL, simulation, software
                   support, datasheet (see einfall/README.md)
rasterfall/        Angst Rasterfall: architecture description and generator,
                   primitives, toolchain (synthesis script, place and route,
                   bitstream), tests, ECP5 emulation, fabric explorer,
                   datasheet (see rasterfall/README.md)
pdks/              process setup shared by the ASIC flows (GF180MCU)
doc/latex/         shared datasheet material (Lone Semiconductor logo, assets)
.github/workflows/ datasheet builds, published on the release "datasheet-main"
```

## Building

Each member builds in its own directory, e.g. `make -C zufall bit` or
`make -C rasterfall test`; see its README. From the top level, `make lint`,
`make sim`, `make datasheet` and `make clean` run the target for every
member.

## Part numbers

Lone Semiconductor part numbers start with LS- and a two-letter member code
(AZ = Angst Zufall, AE = Angst Einfall, AR = Angst Rasterfall). All part
numbers are preliminary and may change.

## LLM-generated code

This project makes use of LLMs for code and documentation.

## License

Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
Released under the Lone Dynamics Open License (LDOL); see `LICENSE.md`.
