# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Rasterfall logic tile timing (OpenROAD/OpenSTA): delays of the path
# classes a timing model needs. Configuration latches are static (timing
# arcs disabled); each experiment in RF_ARCS (asic/sta_arcs.py) holds one
# real configuration on them, so only arcs it enables are timed.
# env: RF_TLEF RF_LEF RF_LIB RF_DEF RF_RCX RF_CORNER (name) RF_NET
# Loads: a single wire spans one tile, a quad four (wire + next input).

read_lef $env(RF_TLEF)
read_lef $env(RF_LEF)
read_liberty $env(RF_LIB)
read_def $env(RF_DEF)
define_process_corner -ext_model_index 0 X
extract_parasitics -ext_model_file $env(RF_RCX)

# configuration storage does not switch during operation
set cfgcells [get_cells -hier -filter "ref_name =~ *latq*"]
foreach c $cfgcells { set_disable_timing $c }
set_false_path -from [get_ports -filter "direction == input" {cfg_* enable gsr}]

create_clock -name gclk0 -period 100 [get_ports gclk0]
create_clock -name gclk1 -period 100 [get_ports gclk1]
create_clock -name v -period 100
set ins  [get_ports {in_is* in_iq* cin}]
set outs [get_ports {out_s* out_q* cout}]
set_input_delay 0 -clock v $ins
set_output_delay 0 -clock v $outs
set_driving_cell -lib_cell gf180mcu_fd_sc_mcu7t5v0__buf_4 $ins
set_load 0.09 [get_ports {out_s* cout}]
set_load 0.30 [get_ports {out_q*}]

# per-arc delays: one real configuration per path class (asic/sta_arcs.py)
set_case_analysis 0 [get_ports gsr]
puts "RFA: corner $env(RF_CORNER)"
source $env(RF_ARCS)
