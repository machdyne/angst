# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Extract a SPICE netlist from the GDS for LVS (Magic). Works in build/asic.
gds read build/asic/angst_asic.gds
cd build/asic
load angst_asic
select top cell
extract all
ext2spice lvs
ext2spice -o angst_asic.ext.spice
puts "ANGST: extracted"
quit -noprompt
