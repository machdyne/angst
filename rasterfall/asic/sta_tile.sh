#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Timing of a routed logic tile at the typical and slow corners.
# usage: asic/sta_tile.sh <tile run dir, e.g. build/asic/logic_latch_u70>
set -e
D=$(cd "$1" && pwd); HERE=$(cd "$(dirname "$0")" && pwd)
PDK_ROOT=${PDK_ROOT:-/home/claude/pdk/eda/share/pdk}
SC=$PDK_ROOT/gf180mcuC/libs.ref/gf180mcu_fd_sc_mcu7t5v0
export RF_TLEF=$SC/techlef/gf180mcu_fd_sc_mcu7t5v0__nom.tlef RF_LEF=$SC/lef/gf180mcu_fd_sc_mcu7t5v0.lef
export RF_DEF=$D/tile.def RF_OUT=$D
python3 "$HERE/sta_arcs.py" "$D/sta_arcs.tcl" > /dev/null
export RF_ARCS=$D/sta_arcs.tcl
for c in tt_025C_3v30:nom ss_125C_3v00:max; do
	export RF_CORNER=${c%%:*} RF_LIB=$SC/lib/gf180mcu_fd_sc_mcu7t5v0__${c%%:*}.lib
	export RF_RCX=$PDK_ROOT/gf180mcuC/libs.tech/openlane/rules.openrcx.gf180mcuC.${c##*:}
	(cd "$D" && ${OPENROAD:-openroad} -no_init -exit "$HERE/sta_tile.tcl") > "$D/sta_$RF_CORNER.log" 2>&1 || { tail -20 "$D/sta_$RF_CORNER.log"; exit 1; }
	grep "^RFA:" "$D/sta_$RF_CORNER.log"
done
