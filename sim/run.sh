#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
# Run the Angst core testbench (Icarus Verilog) for both builds, then the
# I2C timing test:
#   CHAR=0  production (ASIC and LP384 gateware)   CHAR=1  characterization
# From the repository root:  sh sim/run.sh
set -e
mkdir -p build
SRC="rtl/prim/generic/angst_sync.v rtl/prim/generic/angst_rst_sync.v \
     rtl/prim/sim/angst_ro.v \
     rtl/core/angst_prescale.v rtl/core/angst_ero.v rtl/core/angst_health.v \
     rtl/core/angst_freqmon.v rtl/core/angst_i2c.v rtl/core/angst_clkmon.v rtl/core/angst_core.v \
     sim/tb_angst_core.v"
for char in ${CHARS:-0 1}; do
    iverilog -g2005 -Wall -DCHAR=$char -o build/tb_angst_core_$char.vvp $SRC
    vvp -n build/tb_angst_core_$char.vvp
done
# I2C target timing (slow SCL edges, START/STOP hold, clock range)
iverilog -g2005 -Wall -o build/tb_i2c.vvp rtl/prim/generic/angst_sync.v \
    rtl/core/angst_freqmon.v rtl/core/angst_i2c.v sim/tb_i2c.v
vvp -n build/tb_i2c.vvp
