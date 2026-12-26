# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Rasterfall tile trial P&R (OpenROAD). Inputs via env, see run_tile.sh.
set sc gf180mcu_fd_sc_mcu7t5v0
read_lef $env(RF_TLEF)
read_lef $env(RF_LEF)
read_liberty $env(RF_LIB)
read_verilog $env(RF_NET)
link_design $env(RF_TOP)
set out $env(RF_OUT)

# all tile inputs/outputs: generous 20 ns budget, just to drive repair
foreach c {cfg_clk gclk0 gclk1} {
  if {[llength [get_ports -quiet $c]]} { create_clock -name $c -period 20 [get_ports $c] }
}
set_max_fanout [expr {[info exists env(RF_FANOUT)] ? $env(RF_FANOUT) : 10}] [current_design]
# tile outputs drive inter-tile wires: a single spans one tile, a quad four
# (wire + next tile's input); sized by repair_design to this slew limit
set_load 0.09 [get_ports -quiet {out_s* cout}]
set_load 0.30 [get_ports -quiet {out_q*}]
set_driving_cell -lib_cell ${sc}__buf_4 [get_ports -quiet {in_is* in_iq* cin}]
set_max_transition 0.8 [get_ports -quiet {out_s* out_q* cout}]

initialize_floorplan -utilization $env(RF_UTIL) -aspect_ratio 1 -core_space 2.24 -site GF018hv5v_mcu_sc7
source $env(RF_PDKTRACKS)
place_pins -hor_layers Metal3 -ver_layers Metal2 -min_distance 0.56
tapcell -distance 50 -tapcell_master ${sc}__filltie -endcap_master ${sc}__endcap

global_placement -density [expr {$env(RF_UTIL)/100.0 + 0.05}] -skip_io
global_placement -density [expr {$env(RF_UTIL)/100.0 + 0.05}]
set_wire_rc -signal -layer Metal2
set_wire_rc -clock -layer Metal3
estimate_parasitics -placement
repair_design -max_wire_length 800
# buffers land on top of placed cells: re-spread before legalizing
global_placement -incremental -density [expr {min(0.97, $env(RF_UTIL)/100.0 + 0.25)}]
detailed_placement
check_placement -verbose

set_global_routing_layer_adjustment Metal2-Metal5 0.3
set_routing_layers -signal Metal2-Metal5
if {[catch {global_route -congestion_iterations 50 -verbose} err]} {
  puts "RF: global_route FAILED: $err"
}
set db [ord::get_db]; set blk [[$db getChip] getBlock]
set cb [$blk getCoreArea]; set db_ [$blk getDieArea]
set core [list [$cb xMin] [$cb yMin] [$cb xMax] [$cb yMax]]
set die  [list [$db_ xMin] [$db_ yMin] [$db_ xMax] [$db_ yMax]]
set area 0.0; set n 0
foreach inst [$blk getInsts] {
  set m [$inst getMaster]
  if {[string match "*filltie*" [$m getName]] || [string match "*endcap*" [$m getName]]} continue
  set area [expr {$area + [$m getWidth]*[$m getHeight]/4e6}]; incr n
}
set cw [expr {([lindex $core 2]-[lindex $core 0])/2000.0}]
set ch [expr {([lindex $core 3]-[lindex $core 1])/2000.0}]
set dw [expr {([lindex $die 2]-[lindex $die 0])/2000.0}]
set dh [expr {([lindex $die 3]-[lindex $die 1])/2000.0}]
puts [format "RF: target_util=%s cells=%d cell_area_um2=%.0f core=%.1fx%.1f die=%.1fx%.1f die_mm2=%.4f achieved_util=%.3f" \
  $env(RF_UTIL) $n $area $cw $ch $dw $dh [expr {$dw*$dh/1e6}] [expr {$area/($cw*$ch)}]]
if {[info exists env(DROUTE)] && $env(DROUTE)} {
  detailed_route -output_drc $out/droute_drc.rpt -verbose 1
  set drc [exec sh -c "grep -c violation $out/droute_drc.rpt || true"]
  puts "RF: detailed_route drc_violations=$drc"
}
write_def $out/tile.def
