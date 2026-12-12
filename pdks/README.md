# PDKs

One directory per process. The ASIC flow (`asic/`) selects one with
`PDK_NAME` (default `gf180mcu`). A PDK directory provides:

| File | Purpose |
|---|---|
| `pdk.mk` | paths to the installed PDK: liberty, tech/cell LEF, GDS, SPICE, Magic rc, Netgen setup |
| `pdk.tcl` | physical-design settings for OpenROAD: site, tap/endcap/fill cells, power grid, routing layers, tracks |
| `rtl/angst_ro.v` | the ring oscillator built from that PDK's standard cells (same interface as `rtl/prim/ice40/angst_ro.v`) |
| `synth_exclude.cells`, `pnr_exclude.cells` | cells the flow must not use (from the PDK's own flow configuration) |
| `install.sh` | how to install the PDK |

The PDK itself is never copied into this repository; `install.sh` records the
version the flow was tested with.

Adding a PDK (e.g. `sky130`, `ihp-sg13g2`): copy `gf180mcu/`, change the
paths and cell names, and size the ring oscillators for that process
(`asic/scripts/ro_freq.tcl` estimates their frequency after routing).
