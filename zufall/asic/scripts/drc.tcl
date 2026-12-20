# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Full-chip DRC of the GDS (Magic's rule deck for the PDK).
gds read build/asic/zufall_asic.gds
load zufall_asic
select top cell
drc euclidean on
drc style drc(full)
drc check
drc catchup
set n [drc list count total]
puts "ZUFALL: Magic DRC (full): $n errors"
set f [open build/asic/drc.rpt w]
foreach {why boxes} [drc listall why] {
    puts $f "[llength $boxes]  $why"
}
close $f
quit -noprompt
