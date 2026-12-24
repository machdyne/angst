#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Rasterfall ASIC trial: synthesize one tile kind for GF180MCU 7-track and
# place + globally route it with OpenROAD at a given utilisation.
# usage: asic/run_tile.sh <kind> <util%> [cells=std]
# env: PDK_ROOT (contains gf180mcuC), OPENROAD, YOSYS, DROUTE=1 for detailed routing
set -e
KIND=${1:-logic}; UTIL=${2:-60}; CELLS=${3:-std}
HERE=$(cd "$(dirname "$0")" && pwd); TOP=$(dirname "$HERE")
PDK_ROOT=${PDK_ROOT:-/home/claude/pdk/eda/share/pdk}
SC=$PDK_ROOT/gf180mcuC/libs.ref/gf180mcu_fd_sc_mcu7t5v0
export RF_LIB=$SC/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_3v30.lib
export RF_TLEF=$SC/techlef/gf180mcu_fd_sc_mcu7t5v0__nom.tlef
export RF_LEF=$SC/lef/gf180mcu_fd_sc_mcu7t5v0.lef
OUT=$TOP/build/asic/${KIND}_${CELLS}_u${UTIL}; mkdir -p "$OUT"
export RF_OUT=$OUT RF_TOP=rf_tile_$KIND RF_UTIL=$UTIL
# cells: std (flip-flop config), custom (behavioural custom-cell models),
# latch (custom tiles with asic/rfc_cfgrow_latch.v: latch config rows)
if [ "$CELLS" = latch ]; then
	READ_CELLS="read_liberty -lib $RF_LIB
read_verilog -DRF_LATCH_ROWS $TOP/rtl/prims/rf_prims.v $TOP/rtl/prims/rf_ram.v $TOP/rtl/prims/rfc_models.v $HERE/rfc_cfgrow_latch.v
read_verilog $TOP/build/rtl/rasterfall_tiles_custom.v"
else
	READ_CELLS="read_verilog $TOP/rtl/prims/rf_prims.v $TOP/rtl/prims/rf_ram.v $TOP/rtl/prims/rfc_models.v
read_verilog $TOP/build/rtl/rasterfall_tiles_$CELLS.v"
fi
NET=$TOP/build/asic/${KIND}_${CELLS}.v
if [ ! -f "$NET" ]; then
${YOSYS:-yosys} -q -l "$TOP/build/asic/${KIND}_${CELLS}_syn.log" -p "
$READ_CELLS
hierarchy -top rf_tile_$KIND; blackbox rf_ram
synth -flatten -top rf_tile_$KIND
dfflibmap -liberty $RF_LIB
abc -liberty $RF_LIB
hilomap -singleton -hicell gf180mcu_fd_sc_mcu7t5v0__tieh Z -locell gf180mcu_fd_sc_mcu7t5v0__tiel ZN
splitnets -ports; opt_clean -purge
stat -liberty $RF_LIB
write_verilog -noattr -noexpr $NET"
fi
export RF_NET=$NET RF_PDKTRACKS=$HERE/tracks_gf180_7t.tcl
(cd "$OUT" && ${OPENROAD:-openroad} -no_init -exit "$HERE/pnr_tile.tcl") > "$OUT/pnr.log" 2>&1 || { tail -30 "$OUT/pnr.log"; exit 1; }
grep "^RF:" "$OUT/pnr.log"
