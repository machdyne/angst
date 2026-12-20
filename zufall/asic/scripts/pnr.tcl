# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# zufall_asic place and route (OpenROAD). Run via asic/Makefile, which sets
# the environment (PDK paths, CLK_PERIOD, PDK_NAME).
#
# Steps: floorplan, tap/endcap cells, pins, power grid, global and detailed
# placement, design repair, clock trees (system clock and both oscillators),
# fill, global and detailed routing, parasitic extraction, sign-off STA.

set B build/asic
source $::env(PDKS)/$::env(PDK_NAME)/pdk.tcl

proc zufall_log {msg} { puts "ZUFALL: $msg" }

# the oscillator loops must leave the flow exactly as synthesized
proc ro_signature {} {
    set sig {}
    foreach inst [[ord::get_db_block] getInsts] {
        set n [$inst getName]
        if {[string match "u_ro*" $n]} { lappend sig "$n=[[$inst getMaster] getName]" }
    }
    return [lsort $sig]
}

# ---------------------------------------------------------------- design
read_lef $::env(TECH_LEF)
read_lef $::env(CELL_LEF)
read_liberty $::env(LIB_TT)
read_verilog $B/zufall_asic.syn.v
link_design zufall_asic
read_sdc asic/scripts/zufall_asic.sdc
set ro_sig0 [ro_signature]
zufall_log "oscillator cells: [llength $ro_sig0]"

# lock the oscillator loops: instances and loop nets are do-not-touch (the
# output buffers' nets stay free for clock-tree synthesis)
set ro_nets 0
foreach inst [[ord::get_db_block] getInsts] {
    if {![string match "u_ro*" [$inst getName]]} continue
    $inst setDoNotTouch 1
}
foreach net [[ord::get_db_block] getNets] {
    if {[string match "u_ro*.n\\\[*" [$net getName]]} { $net setDoNotTouch 1; incr ro_nets }
}
zufall_log "do-not-touch: oscillator instances and $ro_nets loop nets"

# ---------------------------------------------------------------- floorplan
initialize_floorplan -utilization 45 -aspect_ratio 1 -core_space 12 -site $PDK_SITE
foreach t $PDK_TRACKS {
    lassign $t layer off pitch
    make_tracks $layer -x_offset $off -x_pitch $pitch -y_offset $off -y_pitch $pitch
}
tapcell -distance $PDK_TAP_DIST -tapcell_master $PDK_TAP -endcap_master $PDK_ENDCAP

# ---------------------------------------------------------------- power
set block [ord::get_db_block]
foreach {name type} {VDD POWER VSS GROUND} {
    if {[$block findNet $name] eq ""} {
        set net [odb::dbNet_create $block $name]
        $net setSpecial
        $net setSigType $type
    }
}
# connect cell power pins; called again after cells are added (CTS, repair,
# fill), since this OpenROAD version applies the rules only when called
proc connect_power {} {
    global PDK_PWR_PINS PDK_GND_PINS
    foreach p $PDK_PWR_PINS { add_global_connection -net VDD -pin_pattern "^${p}\$" -power }
    foreach p $PDK_GND_PINS { add_global_connection -net VSS -pin_pattern "^${p}\$" -ground }
}
connect_power
# (add_global_connection applies the connections in this OpenROAD version)
set_voltage_domain -name CORE -power VDD -ground VSS
define_pdn_grid -name grid -starts_with POWER -pins [list $PDK_VSTRAP $PDK_HSTRAP]
add_pdn_ring -grid grid -layers [list $PDK_HSTRAP $PDK_VSTRAP] \
    -widths $PDK_STRAP_WIDTH -spacings $PDK_STRAP_SPACE -core_offsets 2
add_pdn_stripe -grid grid -layer $PDK_RAIL_LAYER -width $PDK_RAIL_WIDTH -followpins
add_pdn_stripe -grid grid -layer $PDK_VSTRAP -width $PDK_STRAP_WIDTH \
    -pitch $PDK_STRAP_PITCH -offset 10 -extend_to_core_ring
add_pdn_connect -grid grid -layers [list $PDK_RAIL_LAYER $PDK_VSTRAP]
add_pdn_connect -grid grid -layers [list $PDK_VSTRAP $PDK_HSTRAP]
pdngen

# ---------------------------------------------------------------- pins
place_pins -hor_layers $PDK_PIN_HLAYER -ver_layers $PDK_PIN_VLAYER

# ---------------------------------------------------------------- placement
global_placement -density 0.55
detailed_placement
estimate_parasitics -placement
repair_design
detailed_placement
# Restore any oscillator cell the optimizer swapped (this OpenROAD version's
# resizer ignores do-not-touch), then verify the loops structurally: the
# driver of every stage input must be the previous stage, so that no buffer
# has been inserted into a loop.
proc ro_restore {sig0 step} {
    set block [ord::get_db_block]
    set fixed 0
    foreach entry $sig0 {
        regexp {^(.*)=(.*)$} $entry -> name master
        set inst [$block findInst $name]
        if {$inst eq ""} { error "ZUFALL: oscillator instance $name removed by $step" }
        if {[[$inst getMaster] getName] ne $master} {
            replace_cell [sta::find_instance $name] [sta::find_liberty_cell $master]
            incr fixed
        }
    }
    foreach inst [$block getInsts] {
        set n [$inst getName]
        if {![string match "u_ro*" $n]} continue
        foreach it [$inst getITerms] {
            if {![$it isInputSignal]} continue
            set net [$it getNet]
            if {$net eq ""} continue
            set drv {}
            foreach it2 [$net getITerms] {
                if {[$it2 isOutputSignal]} { lappend drv [[$it2 getInst] getName] }
            }
            set ok 0
            foreach d $drv { if {[string match "u_ro*" $d]} { set ok 1 } }
            # the enable input is driven from outside the oscillator
            if {!$ok && [[$it getMTerm] getName] ne "A1"} {
                error "ZUFALL: loop of $n broken after $step (driver: $drv)"
            }
        }
    }
    if {$fixed} { zufall_log "restored $fixed oscillator cells after $step" }
    return $fixed
}
if {[ro_restore $ro_sig0 repair_design]} { detailed_placement }

# ---------------------------------------------------------------- clock trees
clock_tree_synthesis -root_buf $PDK_CTS_ROOT -buf_list $PDK_CTS_BUFS
set_propagated_clock [all_clocks]
estimate_parasitics -placement
repair_timing -hold
detailed_placement
if {[ro_restore $ro_sig0 "CTS / hold repair"]} { detailed_placement }
filler_placement $PDK_FILL
check_placement

# ---------------------------------------------------------------- routing
set_routing_layers -signal $PDK_SIG_LAYERS -clock $PDK_SIG_LAYERS
global_route -guide_file $B/route.guide -congestion_iterations 50
detailed_route -output_drc $B/route_drc.rpt \
    -bottom_routing_layer $PDK_DRT_BOTTOM -top_routing_layer $PDK_DRT_TOP -verbose 0

# ---------------------------------------------------------------- outputs
connect_power
write_def $B/zufall_asic.def
write_verilog $B/zufall_asic.pnr.v
write_verilog -include_pwr_gnd $B/zufall_asic.lvs.v

# ---------------------------------------------------------------- sign-off STA
set rcx $::env(PDK_ROOT)/$::env(PDK)/libs.tech/librelane/rules.openrcx.$::env(PDK).nom
if {[file exists $rcx]} {
    define_process_corner -ext_model_index 0 X
    extract_parasitics -ext_model_file $rcx
    write_spef $B/zufall_asic.spef
    read_spef $B/zufall_asic.spef
    zufall_log "parasitics: extracted (OpenRCX)"
} else {
    estimate_parasitics -global_routing
    zufall_log "parasitics: estimated (no OpenRCX rules)"
}
sta::redirect_file_begin $B/sta.rpt
report_checks -path_delay min_max -format full_clock_expanded -group_count 3
report_check_types -max_slew -max_capacitance -max_fanout -violators
sta::redirect_file_end
foreach clk {clk ro1 ro2} {
    set p [lindex [find_timing_paths -path_group $clk -path_delay max -group_count 1] 0]
    if {$p ne ""} {
        zufall_log [format "%-4s worst setup slack %s ns" $clk [sta::format_time [$p slack] 3]]
    }
}
zufall_log "worst hold slack [sta::format_time [sta::worst_slack_cmd min] 3] ns"

# die and utilization
set die [$block getDieArea]
set dbu [$block getDbUnitsPerMicron]
set w [expr {double([$die xMax] - [$die xMin]) / $dbu}]
set h [expr {double([$die yMax] - [$die yMin]) / $dbu}]
zufall_log [format "die %.1f x %.1f um = %.4f mm2" $w $h [expr {$w * $h / 1e6}]]
report_design_area
set drc_count 0
if {[file exists $B/route_drc.rpt]} {
    set f [open $B/route_drc.rpt]
    set drc_count [regexp -all {violation type} [read $f]]
    close $f
}
zufall_log "detailed-route DRC violations: $drc_count"
