# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Rasterfall fabric (any geometry), flat P&R trial (OpenROAD, GF180MCU 7-track).
# env: RF_TLEF RF_LEF RF_LIB RF_SRAM_LEF RF_SRAM_LIB RF_NET RF_OUT
#      RF_PDKTRACKS RF_DIE_W RF_DIE_H (um) RF_STAGE (place|route|droute)
set sc gf180mcu_fd_sc_mcu7t5v0
set sram gf180mcu_fd_ip_sram__sram512x8m8wm1
set out $env(RF_OUT)
set stage $env(RF_STAGE)

proc rf_report {tag} {
  set blk [[[ord::get_db] getChip] getBlock]
  set std 0.0; set mac 0.0; set n 0; set nb 0
  foreach inst [$blk getInsts] {
    set m [$inst getMaster]; set a [expr {[$m getWidth]*[$m getHeight]/4e6}]
    if {[$m isBlock]} { set mac [expr {$mac+$a}]; continue }
    if {[string match "*filltie*" [$m getName]] || [string match "*endcap*" [$m getName]]} continue
    set std [expr {$std+$a}]; incr n
    if {[string match "*buf*" [$m getName]]} { incr nb }
  }
  set c [$blk getCoreArea]
  set ca [expr {([$c xMax]-[$c xMin])*([$c yMax]-[$c yMin])/4e6}]
  puts [format "RF: %s std_cells=%d (buffers %d) std_mm2=%.3f macro_mm2=%.3f core_mm2=%.3f util_std_over_free=%.3f" \
    $tag $n $nb [expr {$std/1e6}] [expr {$mac/1e6}] [expr {$ca/1e6}] [expr {$std/($ca-$mac*1.1)}]]
}

proc rf_clocks {} {
  create_clock -name cfg_clk -period 20 [get_ports cfg_clk]
  create_clock -name clk_int -period 20 [get_ports clk_int]
  set_max_fanout 10 [current_design]
}

read_lef $env(RF_TLEF)
read_lef $env(RF_LEF)
read_lef $env(RF_SRAM_LEF)
if {$stage ne "droute"} {
  read_liberty $env(RF_LIB)
  read_liberty $env(RF_SRAM_LIB)
}

if {$stage eq "place"} {
  read_verilog $env(RF_NET)
  link_design rasterfall_fabric_$env(RF_GEOM)
  rf_clocks
  set W $env(RF_DIE_W); set H $env(RF_DIE_H)
  initialize_floorplan -die_area "0 0 $W $H" -core_area "10.08 11.76 [expr {$W-10.08}] [expr {$H-11.76}]" -site GF018hv5v_mcu_sc7
  source $env(RF_PDKTRACKS)

  # SRAM column in the middle, like the RAM column of the fabric
  set blk [[[ord::get_db] getChip] getBlock]
  set mw 431.86; set mh 484.88
  set x0 [expr {round(($W-$mw)/2/0.56)*0.56}]
  set macros [lsort [get_cells -hier -filter "ref_name == $sram"]]
  set nm [llength $macros]
  set gap [expr {($H - $nm*$mh)/($nm+1.0)}]
  set i 0
  foreach inst $macros {
    set name [get_full_name $inst]
    set y [expr {round(($gap + $i*($mh+$gap))/3.92)*3.92}]
    place_cell -inst_name $name -origin "$x0 $y" -orient R0 -status FIRM
    set h 14.0
    odb::dbBlockage_create $blk [expr {int(($x0-$h)*2000)}] [expr {int(($y-$h)*2000)}] \
      [expr {int(($x0+$mw+$h)*2000)}] [expr {int(($y+$mh+$h)*2000)}]
    incr i
  }
  puts "RF: placed $i SRAM macros at x=$x0"
  place_pins -hor_layers Metal3 -ver_layers Metal2 -min_distance 2
  tapcell -distance 50 -tapcell_master ${sc}__filltie -endcap_master ${sc}__endcap -halo_width_x 14 -halo_width_y 14

  # power grid: M1 rails, M4 vertical + M5 horizontal straps, macros via M3->M4
  add_global_connection -net VDD -pin_pattern {^VDD$} -power
  add_global_connection -net VSS -pin_pattern {^VSS$} -ground
  add_global_connection -net VDD -pin_pattern {^VNW$} -power
  add_global_connection -net VSS -pin_pattern {^VPW$} -ground
  set_voltage_domain -name CORE -power VDD -ground VSS
  define_pdn_grid -name core
  add_pdn_stripe -grid core -layer Metal1 -width 0.6 -followpins
  add_pdn_stripe -grid core -layer Metal4 -width 1.6 -pitch 80 -offset 20
  add_pdn_stripe -grid core -layer Metal5 -width 1.6 -pitch 80 -offset 20
  add_pdn_connect -grid core -layers {Metal1 Metal4}
  add_pdn_connect -grid core -layers {Metal4 Metal5}
  define_pdn_grid -name sram -macro -cells $sram -halo 5
  add_pdn_stripe -grid sram -layer Metal4 -width 1.6 -pitch 40 -offset 10
  add_pdn_connect -grid sram -layers {Metal3 Metal4}
  add_pdn_connect -grid sram -layers {Metal4 Metal5}
  pdngen

  global_placement -density 0.80 -skip_io
  global_placement -density 0.80
  set_wire_rc -signal -layer Metal2
  set_wire_rc -clock -layer Metal3
  estimate_parasitics -placement
  repair_design -max_wire_length 800
  write_db $out/repaired.odb
  # buffers land on top of placed cells: re-spread before legalizing
  global_placement -incremental -density 0.84
  detailed_placement
  write_db $out/legal.odb
}
if {$stage eq "cts"} {
  read_db $out/legal.odb
  rf_clocks
  set_wire_rc -signal -layer Metal2
  set_wire_rc -clock -layer Metal3
}
if {$stage eq "place" || $stage eq "cts"} {
  clock_tree_synthesis -clk_nets cfg_clk -root_buf ${sc}__clkbuf_16 \
    -buf_list "${sc}__clkbuf_2 ${sc}__clkbuf_4 ${sc}__clkbuf_8" -sink_clustering_enable
  detailed_placement
  check_placement
  rf_report placed
  write_db $out/placed.odb
}
if {$stage eq "route"} {
  read_db $out/placed.odb
  rf_clocks
}
if {$stage eq "droute"} {
  # memory: no liberty/STA, single thread (8 GB machine)
  read_db $out/placed.odb
}

if {$stage eq "place" || $stage eq "cts" || $stage eq "route"} {
  set_routing_layers -signal Metal2-Metal5 -clock Metal2-Metal5
  set_global_routing_layer_adjustment Metal2-Metal5 0.1
  if {[catch {global_route -congestion_iterations 50 -verbose} err]} { puts "RF: global_route FAILED: $err" }
  rf_report groute
  write_db $out/groute.odb
  set_wire_rc -signal -layer Metal2
  estimate_parasitics -global_routing
  report_worst_slack -max
  report_tns
}

if {$stage eq "droute"} {
  set_routing_layers -signal Metal2-Metal5 -clock Metal2-Metal5
  set_global_routing_layer_adjustment Metal2-Metal5 0.1
  global_route -congestion_iterations 50
  set_thread_count [expr {[info exists env(RF_THREADS)] ? $env(RF_THREADS) : 1}]
  detailed_route -output_drc $out/droute_drc.rpt -verbose 1
  rf_report droute
  write_db $out/droute.odb
}
