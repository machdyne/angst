# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Timing constraints for einfall_asic. System clock from the CLK pad (the
# internal oscillator, once added, drives the same net); Zufall's two ring
# oscillators are asynchronous domains, as in zufall/asic.

set period $::env(CLK_PERIOD)
create_clock -name clk -period $period [get_ports clk]
create_clock -name ro1 -period 8.7  [get_pins {u_ro1.u_out/Z}]
create_clock -name ro2 -period 12.0 [get_pins {u_ro2.u_out/Z}]
set_clock_groups -asynchronous -group {clk} -group {ro1} -group {ro2}
set_disable_timing -from A2 -to ZN [get_cells {u_ro1.u_nand u_ro2.u_nand}]

# asynchronous pins (synchronized inside the SoC)
set_false_path -from [get_ports {rst_n a_in b_in cd_in*}]

# SPI memory: MISO is sampled on the system clock; allow the pad and the
# board 30 % of the period each way
set_input_delay  [expr {0.3 * $period}] -clock clk [get_ports miso]
set_output_delay [expr {0.3 * $period}] -clock clk [get_ports {mcs_n msck mosi}]
set_load 0.05 [all_outputs]
set_driving_cell -lib_cell $::env(SCL)__inv_1 -pin ZN [all_inputs]
