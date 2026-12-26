# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# einfall_asic place and route (OpenROAD) in the core area of the wafer.space
# 0.5x0.5 slot: 1052 x 1647 um (CORE_AREA [442 442 1494 2089] of the slot's
# 1936 x 2531 um die). Run via asic/Makefile.
#
# Floorplan: the four SRAM macros in the corners, pins facing the middle
# (bottom row mirrored); the logic fills the band between the rows and the
# channel between the columns. The pads Einfall uses (clk, rst_n, bidir_0..7)
# are on the south side of the padframe, so the block's pins go on the south
# edge, in the channel.

set B $::env(EF_B)
source $::env(PDKS)/$::env(PDK_NAME)/pdk.tcl
set sram $::env(SRAM_NAME)
set droute $::env(DROUTE)

proc ef_log {msg} { puts "EINFALL: $msg" }

proc ef_area {tag} {
    set blk [ord::get_db_block]
    set dbu [$blk getDbUnitsPerMicron]
    set std 0.0; set mac 0.0; set n 0
    foreach inst [$blk getInsts] {
        set m [$inst getMaster]
        set a [expr {double([$m getWidth]) * [$m getHeight] / $dbu / $dbu}]
        if {[$m isBlock]} { set mac [expr {$mac + $a}]; continue }
        set nm [$m getName]
        if {[string match "*fill*" $nm] || [string match "*endcap*" $nm]} continue
        set std [expr {$std + $a}]; incr n
    }
    set c [$blk getCoreArea]
    set ca [expr {double([$c dx]) * [$c dy] / $dbu / $dbu}]
    ef_log [format "%s: %d cells, std %.3f mm2, SRAM %.3f mm2, core %.3f mm2, std / (core - SRAM) %.0f %%" \
        $tag $n [expr {$std / 1e6}] [expr {$mac / 1e6}] [expr {$ca / 1e6}] [expr {100.0 * $std / ($ca - $mac)}]]
}

# ring-oscillator cells must leave the flow as synthesized (see zufall/asic)
proc ro_signature {} {
    set sig {}
    foreach inst [[ord::get_db_block] getInsts] {
        set n [$inst getName]
        if {[string match "u_ro*" $n]} { lappend sig "$n=[[$inst getMaster] getName]" }
    }
    return [lsort $sig]
}
proc ro_restore {sig0 step} {
    set block [ord::get_db_block]
    set fixed 0
    foreach entry $sig0 {
        regexp {^(.*)=(.*)$} $entry -> name master
        set inst [$block findInst $name]
        if {$inst eq ""} { error "EINFALL: oscillator instance $name removed by $step" }
        if {[[$inst getMaster] getName] ne $master} {
            replace_cell [sta::find_instance $name] [sta::find_liberty_cell $master]
            incr fixed
        }
    }
    if {$fixed} { ef_log "restored $fixed oscillator cells after $step" }
    return $fixed
}

# ---------------------------------------------------------------- design
read_lef $::env(TECH_LEF)
read_lef $::env(CELL_LEF)
read_lef $::env(SRAM_LEF)
read_liberty $::env(LIB_TT)
read_liberty $::env(SRAM_LIB)
read_verilog $B/einfall_asic.syn.v
link_design einfall_asic
read_sdc asic/scripts/einfall_asic.sdc
set ro_sig0 [ro_signature]
foreach inst [[ord::get_db_block] getInsts] {
    if {[string match "u_ro*" [$inst getName]]} { $inst setDoNotTouch 1 }
}
foreach net [[ord::get_db_block] getNets] {
    if {[string match "u_ro*.n\\\[*" [$net getName]]} { $net setDoNotTouch 1 }
}

# ---------------------------------------------------------------- floorplan
set W 1052.0
set H 1647.0
initialize_floorplan -die_area "0 0 $W $H" -core_area "3.36 3.92 [expr {$W - 3.36}] [expr {$H - 3.92}]" -site $PDK_SITE
foreach t $PDK_TRACKS {
    lassign $t layer off pitch
    make_tracks $layer -x_offset $off -x_pitch $pitch -y_offset $off -y_pitch $pitch
}

set block [ord::get_db_block]
set dbu [$block getDbUnitsPerMicron]
set macros {}
foreach inst [$block getInsts] {
    if {[[$inst getMaster] getName] eq $sram} { lappend macros [list [$inst getName] $inst] }
}
set macros [lsort -index 0 $macros]
set m0 [[lindex $macros 0 1] getMaster]
set mw [expr {double([$m0 getWidth]) / $dbu}]
set mh [expr {double([$m0 getHeight]) / $dbu}]
ef_log "[llength $macros] SRAM macros"
set halo 12.0
set xl 3.36
set xr [expr {floor(($W - 3.36 - $mw) / 0.56) * 0.56}]
set yb 3.92
set yt [expr {floor(($H - 3.92 - $mh) / 3.92) * 3.92}]
# lanes 0..3: bottom left, bottom right (mirrored: pins up), top left, top right
set spots [list [list $xl $yb MX] [list $xr $yb MX] [list $xl $yt R0] [list $xr $yt R0]]
set i 0
foreach m $macros {
    lassign [lindex $spots $i] x y o
    lassign $m mname inst
    $inst setOrient $o
    $inst setLocation [expr {int(round($x * $dbu))}] [expr {int(round($y * $dbu))}]
    $inst setPlacementStatus FIRM
    set bb [$inst getBBox]
    odb::dbBlockage_create $block [expr {[$bb xMin] - int($halo * $dbu)}] [expr {[$bb yMin] - int($halo * $dbu)}] \
        [expr {[$bb xMax] + int($halo * $dbu)}] [expr {[$bb yMax] + int($halo * $dbu)}]
    ef_log [format "SRAM %s at (%.1f, %.1f) %s, %.2f x %.2f um" $mname \
        [expr {double([$bb xMin]) / $dbu}] [expr {double([$bb yMin]) / $dbu}] $o $mw $mh]
    incr i
}
tapcell -distance $PDK_TAP_DIST -tapcell_master $PDK_TAP -endcap_master $PDK_ENDCAP \
    -halo_width_x $halo -halo_width_y $halo

# ---------------------------------------------------------------- power
foreach {name type} {VDD POWER VSS GROUND} {
    if {[$block findNet $name] eq ""} {
        set net [odb::dbNet_create $block $name]
        $net setSpecial
        $net setSigType $type
    }
}
proc connect_power {} {
    global PDK_PWR_PINS PDK_GND_PINS
    foreach p $PDK_PWR_PINS { add_global_connection -net VDD -pin_pattern "^${p}\$" -power }
    foreach p $PDK_GND_PINS { add_global_connection -net VSS -pin_pattern "^${p}\$" -ground }
}
connect_power
set_voltage_domain -name CORE -power VDD -ground VSS
define_pdn_grid -name grid -starts_with POWER
add_pdn_stripe -grid grid -layer $PDK_RAIL_LAYER -width $PDK_RAIL_WIDTH -followpins
add_pdn_stripe -grid grid -layer $PDK_VSTRAP -width $PDK_STRAP_WIDTH -pitch $PDK_STRAP_PITCH -offset 10
add_pdn_stripe -grid grid -layer $PDK_HSTRAP -width $PDK_STRAP_WIDTH -pitch $PDK_STRAP_PITCH -offset 10
add_pdn_connect -grid grid -layers [list $PDK_RAIL_LAYER $PDK_VSTRAP]
add_pdn_connect -grid grid -layers [list $PDK_VSTRAP $PDK_HSTRAP]
define_pdn_grid -name sram -macro -cells $sram -halo 5
add_pdn_stripe -grid sram -layer $PDK_VSTRAP -width $PDK_STRAP_WIDTH -pitch 25 -offset 8
add_pdn_connect -grid sram -layers [list Metal3 $PDK_VSTRAP]
add_pdn_connect -grid sram -layers [list $PDK_VSTRAP $PDK_HSTRAP]
pdngen

# ---------------------------------------------------------------- pins
# south edge, in the channel between the bottom macros
set c0 [expr {int($xl + $mw + $halo + 10)}]
set c1 [expr {int($xr - $halo - 10)}]
place_pins -hor_layers $PDK_PIN_HLAYER -ver_layers $PDK_PIN_VLAYER -min_distance 4 \
    -exclude "bottom:0-$c0" -exclude "bottom:$c1-[expr {int($W)}]" \
    -exclude "left:*" -exclude "right:*" -exclude "top:*"

# ---------------------------------------------------------------- placement
ef_area synthesized
global_placement -density 0.70 -skip_io
global_placement -density 0.70
estimate_parasitics -placement
repair_design
if {[ro_restore $ro_sig0 repair_design]} { }
global_placement -incremental -density 0.72
detailed_placement
ef_area repaired

# ---------------------------------------------------------------- clock trees
clock_tree_synthesis -root_buf $PDK_CTS_ROOT -buf_list $PDK_CTS_BUFS -sink_clustering_enable
set_propagated_clock [all_clocks]
estimate_parasitics -placement
repair_timing -hold
detailed_placement
if {[ro_restore $ro_sig0 "CTS / hold repair"]} { detailed_placement }
check_placement
ef_area placed
write_db $B/placed.odb

# ---------------------------------------------------------------- routing
set_routing_layers -signal $PDK_SIG_LAYERS -clock $PDK_SIG_LAYERS
global_route -guide_file $B/route.guide -congestion_iterations 50 -verbose
estimate_parasitics -global_routing
set p [lindex [find_timing_paths -path_group clk -path_delay max -group_count 1] 0]
ef_log [format "global route: clk worst setup slack %s ns (period %s ns), worst hold slack %s ns" \
    [sta::format_time [$p slack] 3] $::env(CLK_PERIOD) [sta::format_time [sta::worst_slack_cmd min] 3]]
write_db $B/groute.odb

if {$droute} {
    filler_placement $PDK_FILL
    detailed_route -output_drc $B/route_drc.rpt \
        -bottom_routing_layer $PDK_DRT_BOTTOM -top_routing_layer $PDK_DRT_TOP -verbose 0
    connect_power
    write_db $B/droute.odb
    set drc_count 0
    if {[file exists $B/route_drc.rpt]} {
        set f [open $B/route_drc.rpt]
        set drc_count [regexp -all {violation type} [read $f]]
        close $f
    }
    ef_log "detailed-route DRC violations: $drc_count"
    set rcx $::env(PDK_ROOT)/$::env(PDK)/libs.tech/librelane/rules.openrcx.$::env(PDK).nom
    if {[file exists $rcx]} {
        define_process_corner -ext_model_index 0 X
        extract_parasitics -ext_model_file $rcx
        write_spef $B/einfall_asic.spef
        read_spef $B/einfall_asic.spef
        ef_log "parasitics: extracted (OpenRCX)"
    }
    set p [lindex [find_timing_paths -path_group clk -path_delay max -group_count 1] 0]
    ef_log [format "routed: clk worst setup slack %s ns (period %s ns), worst hold slack %s ns" \
        [sta::format_time [$p slack] 3] $::env(CLK_PERIOD) [sta::format_time [sta::worst_slack_cmd min] 3]]
}
sta::redirect_file_begin $B/sta.rpt
report_checks -path_delay min_max -group_count 3
report_check_types -max_slew -max_capacitance -max_fanout -violators
sta::redirect_file_end
write_def $B/einfall_asic.def
ef_area final
