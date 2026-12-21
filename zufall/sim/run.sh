#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
# Run the Zufall core testbench (Icarus Verilog) for both builds, then the
# I2C timing test:
#   CHAR=0  production (ASIC and LP384 gateware)   CHAR=1  characterization
# From zufall/:  sh sim/run.sh
set -e
mkdir -p build
SRC="rtl/prim/generic/zufall_sync.v rtl/prim/generic/zufall_rst_sync.v \
     rtl/prim/sim/zufall_ro.v \
     rtl/core/zufall_prescale.v rtl/core/zufall_ero.v rtl/core/zufall_health.v \
     rtl/core/zufall_freqmon.v rtl/core/zufall_i2c.v rtl/core/zufall_clkmon.v rtl/core/zufall_engine.v rtl/core/zufall_core.v \
     sim/tb_zufall_core.v"
for char in ${CHARS:-0 1}; do
    iverilog -g2005 -Wall -DCHAR=$char -o build/tb_zufall_core_$char.vvp $SRC
    vvp -n build/tb_zufall_core_$char.vvp
done
# I2C slave timing (slow SCL edges, START/STOP hold, clock range)
iverilog -g2005 -Wall -o build/tb_i2c.vvp rtl/prim/generic/zufall_sync.v \
    rtl/core/zufall_freqmon.v rtl/core/zufall_i2c.v sim/tb_i2c.v
vvp -n build/tb_i2c.vvp
