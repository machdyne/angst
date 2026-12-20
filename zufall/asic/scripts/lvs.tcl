# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# LVS (Netgen): layout netlist extracted by Magic against the routed netlist
# with power pins; the standard cells' transistor netlists come from the PDK.
set layout [readnet spice build/asic/zufall_asic.ext.spice]
set source [readnet spice $::env(CELL_SPICE)]
readnet verilog build/asic/zufall_asic.lvs.v $source
lvs "$layout zufall_asic" "$source zufall_asic" $::env(NETGEN_SETUP) build/asic/lvs.rpt -json
quit
