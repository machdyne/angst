# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# DEF -> GDS (Magic), with the standard cells' layout from the PDK's GDS.
drc off
gds readonly true
gds rescale false
gds read $::env(CELL_GDS)
lef read $::env(TECH_LEF)
def read build/asic/zufall_asic.def
load zufall_asic
select top cell
gds write build/asic/zufall_asic.gds
puts "ZUFALL: GDS written"
quit -noprompt
