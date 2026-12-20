# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Timing constraints for zufall_asic (macro). Three asynchronous clock
# domains: the system clock and the two ring oscillators.

set period $::env(CLK_PERIOD)
create_clock -name clk -period $period [get_ports clk]

# ring oscillators: the clock source is each oscillator's output buffer.
# Post-route STA puts them at ~75 MHz (RO1, 13.3 ns) and ~54 MHz (RO2,
# 18.5 ns) typical; the logic in each domain is checked at 65 % of that
# period (oscillator and logic delays scale together across corners).
create_clock -name ro1 -period 8.7  [get_pins {u_ro1.u_out/Z}]
create_clock -name ro2 -period 12.0 [get_pins {u_ro2.u_out/Z}]
set_clock_groups -asynchronous -group {clk} -group {ro1} -group {ro2}

# break each oscillator loop at the NAND feedback input for analysis
set_disable_timing -from A2 -to ZN [get_cells {u_ro1.u_nand u_ro2.u_nand}]

# asynchronous inputs (synchronized inside the core)
set_false_path -from [get_ports {rst_n scl sda_i}]

set_output_delay [expr {0.2 * $period}] -clock clk [get_ports {out strobe fault sda_oe}]
set_load 0.05 [all_outputs]
set_driving_cell -lib_cell $::env(SCL)__inv_1 -pin ZN [all_inputs]
