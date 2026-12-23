#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Rasterfall fabric flat P&R trial. usage: asic/run_fabric.sh <stage> [W H]
# env GEOM=full|r4x4|r2x2 (default full)
# stage: syn | place | cts | route | droute   (W/H die size in um, default 3200 3080)
set -e
STAGE=${1:-place}; W=${2:-3400}; H=${3:-3300}; GEOM=${GEOM:-full}
HERE=$(cd "$(dirname "$0")" && pwd); TOP=$(dirname "$HERE")
PDK_ROOT=${PDK_ROOT:-/home/claude/pdk/eda/share/pdk}
SC=$PDK_ROOT/gf180mcuC/libs.ref/gf180mcu_fd_sc_mcu7t5v0
SR=$PDK_ROOT/gf180mcuC/libs.ref/gf180mcu_fd_ip_sram
export RF_LIB=$SC/lib/gf180mcu_fd_sc_mcu7t5v0__tt_025C_3v30.lib
export RF_TLEF=$SC/techlef/gf180mcu_fd_sc_mcu7t5v0__nom.tlef
export RF_LEF=$SC/lef/gf180mcu_fd_sc_mcu7t5v0.lef
export RF_SRAM_LEF=$SR/lef/gf180mcu_fd_ip_sram__sram512x8m8wm1.lef
export RF_SRAM_LIB=$SR/lib/gf180mcu_fd_ip_sram__sram512x8m8wm1__tt_025C_3v30.lib
export RF_PDKTRACKS=$HERE/tracks_gf180_7t.tcl
OUT=$TOP/build/asic/${GEOM}_${W}x${H}; mkdir -p "$OUT" "$TOP/build/asic/$GEOM"
export RF_OUT=$OUT RF_DIE_W=$W RF_DIE_H=$H RF_STAGE=$STAGE RF_GEOM=$GEOM
export RF_NET=$TOP/build/asic/$GEOM/fabric.v
cd "$TOP"
if [ "$STAGE" = syn ] || [ ! -f "$RF_NET" ]; then
	sed "s|@LIB@|$RF_LIB|g; s|@SRAM_LIB@|$RF_SRAM_LIB|g; s|@GEOM@|$GEOM|g; s|@NET@|$RF_NET|g" asic/syn_fabric.ys.in > build/asic/$GEOM/syn.ys
	${YOSYS:-yosys} -q -l build/asic/$GEOM/syn.log -s build/asic/$GEOM/syn.ys
	[ "$STAGE" = syn ] && exit 0
fi
(cd "$OUT" && ${OPENROAD:-openroad} -no_init -exit "$HERE/pnr_fabric.tcl") > "$OUT/$STAGE.log" 2>&1 || { tail -30 "$OUT/$STAGE.log"; exit 1; }
grep "^RF:" "$OUT/$STAGE.log"
