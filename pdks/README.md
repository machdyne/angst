# PDKs

Process setup shared by every ASIC flow in this repository (e.g.
`zufall/asic/`). One directory per process; a flow selects one with
`PDK_NAME` (default `gf180mcu`). A PDK directory provides:

| File | Purpose |
|---|---|
| `pdk.mk` | paths to the installed PDK: liberty, tech/cell LEF, GDS, SPICE, Magic rc, Netgen setup |
| `pdk.tcl` | physical-design settings for OpenROAD: site, tap/endcap/fill cells, power grid, routing layers, tracks |
| `synth_exclude.cells`, `pnr_exclude.cells` | cells the flow must not use (from the PDK's own flow configuration) |
| `install.sh` | how to install the PDK |

The PDK itself is never copied into this repository; `install.sh` records the
version the flow was tested with.

Process-specific cells that belong to one IP stay with that IP, e.g.
Zufall's ring oscillators in `zufall/rtl/prim/<pdk>/zufall_ro.v`.

Adding a PDK (e.g. `sky130`, `ihp-sg13g2`): copy `gf180mcu/` and change the
paths and cell names; then add the IP-specific cells (for Zufall: size the
ring oscillators for that process; `zufall/asic/scripts/ro_freq.tcl`
estimates their frequency after routing).
