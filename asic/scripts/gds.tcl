# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# DEF -> GDS (Magic), with the standard cells' layout from the PDK's GDS.
drc off
gds readonly true
gds rescale false
gds read $::env(CELL_GDS)
lef read $::env(TECH_LEF)
def read build/asic/angst_asic.def
load angst_asic
select top cell
gds write build/asic/angst_asic.gds
puts "ANGST: GDS written"
quit -noprompt
