# Angst

Angst is a family of long-lived, openly licensed silicon by [Lone Semiconductor](https://lonesemi.com/). Every member is published in full (RTL, test benches, FPGA gateware, datasheet), runs as gateware on an FPGA before it exists as silicon, and is built with open-source tools from RTL to GDS.

| Member | What | Directory | Datasheet | Status |
|---|---|---|---|---|
| **Angst Zufall** | open ring-oscillator true random number generator, as a stand-alone device or as IP | [`zufall/`](zufall/) | [PDF](../../releases/download/datasheet-main/angst-zufall-datasheet.pdf) | gateware for the iCE40LP384, tested on hardware; ASIC under evaluation |

More members may follow. Zufall was called Angst until December 2026; the
name now stands for the family.

## Principles

* **Same RTL on the FPGA and in silicon.** Each member is proven as gateware
  first; the silicon uses the same configuration.
* **IP or stand-alone.** Members are designed so that they can be built as
  a device of their own (with the pinout in their datasheet) or integrated
  into a larger chip.
* **Open tools only:** Yosys, nextpnr, Icarus Verilog, Verilator for the
  FPGA builds; Yosys, OpenROAD, Magic, Netgen with an open PDK for the ASIC
  flows.
* **Long service life by design:** no non-volatile memory on the dies,
  fail-safe behaviour, conservative design rules.

## Repository layout

```
zufall/            Angst Zufall: RTL, simulation, FPGA and ASIC builds, tools,
                   datasheet, measurements (see zufall/README.md)
pdks/              process setup shared by the ASIC flows (GF180MCU)
doc/latex/         shared datasheet material (Lone Semiconductor logo, assets)
.github/workflows/ datasheet builds, published on the release "datasheet-main"
```

## Building

Each member builds in its own directory, e.g. `make -C zufall bit`; see its
README. From the top level, `make lint`, `make sim`, `make datasheet` and
`make clean` run the target for every member.

## Part numbers

Lone Semiconductor part numbers start with LS- and a two-letter member code
(AZ = Angst Zufall). All part numbers are preliminary and may change.

## LLM-generated code

This project makes use of LLMs for code and documentation.

## License

Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
Released under the Lone Dynamics Open License (LDOL); see `LICENSE.md`.
