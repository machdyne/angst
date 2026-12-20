# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Estimate the ring-oscillator frequencies of the routed layout with STA
# (extracted parasitics, liberty corner from LIB_TT). An estimate only:
# confirm with SPICE simulation of the extracted oscillators.
read_lef $::env(TECH_LEF)
read_lef $::env(CELL_LEF)
read_liberty $::env(LIB_TT)
read_def build/asic/zufall_asic.def
read_sdc asic/scripts/zufall_asic.sdc
read_spef build/asic/zufall_asic.spef
foreach ro {u_ro1 u_ro2} {
    set n [llength [get_cells "$ro.*"]]
    set_max_delay 100 -from [get_pins "$ro.u_nand/ZN"] -to [get_pins "$ro.u_out/I"]
    set d {}
    foreach e {rise fall} {
        set p [lindex [find_timing_paths -${e}_from [get_pins "$ro.u_nand/ZN"] -to [get_pins "$ro.u_out/I"] -path_delay max] 0]
        lappend d [$p data_arrival_time]
    }
    # one period = the loop traversed with both edges (+ NAND A2->ZN, ~1 stage)
    set per [expr {([lindex $d 0] + [lindex $d 1]) * ($n - 1.0) / ($n - 2.0)}]
    puts [format "RO %s stages %d  half-loops %.3f / %.3f ns  period ~%.2f ns  f ~%.0f MHz" $ro [expr {$n-1}] [expr {[lindex $d 0]*1e9}] [expr {[lindex $d 1]*1e9}] [expr {$per*1e9}] [expr {1e-6/$per}]]
}
exit
