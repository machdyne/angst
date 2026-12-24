#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Formal equivalence of the two tile implementations: for every tile kind,
# rf_tile_<kind> with standard cells vs. with the custom-cell models.
# The proof matches the identically named signals of both versions (every
# configuration bit, every multiplexer output, every cell input and output)
# and proves each equal, by bounded checking and then induction, for every
# sequence of configuration writes and reads and every input. Matching
# signal by signal cuts the combinational loops a configuration can create
# (a looped circuit has no single value, so a whole-tile miter would report
# false differences).
#   rf_cells_equiv.sh [BUILD_DIR] [DEPTH]
set -e
B=${1:-build}
DEPTH=${2:-5}
D=$(dirname "$0")/..
KINDS=${KINDS:-$(grep -o "^module rf_tile_[a-z_]*" $B/rtl/rasterfall_tiles_std.v | sed 's/module rf_tile_//')}
fail=0
for k in $KINDS; do
	cat > $B/cells_equiv_$k.ys <<YS
read_verilog -DRF_FORMAL $D/rtl/prims/rf_prims.v $D/rtl/prims/rf_ram.v $D/rtl/prims/rfc_models.v
# the RAM block is the same cell in both versions: compared as a black box
blackbox rf_ram
read_verilog $B/rtl/rasterfall_tiles_std.v
rename rf_tile_$k gold
delete rf_tile_*
read_verilog $B/rtl/rasterfall_tiles_custom.v
rename rf_tile_$k gate
delete rf_tile_*
hierarchy -check
proc
flatten gold gate
opt_clean
async2sync
equiv_make gold gate equiv
hierarchy -top equiv
equiv_simple -seq $DEPTH
equiv_induct -seq $DEPTH
equiv_status -assert
YS
	if yosys -q -l $B/cells_equiv_$k.log $B/cells_equiv_$k.ys > /dev/null 2>&1 &&
	   grep -q "Equivalence successfully proven" $B/cells_equiv_$k.log; then
		echo "CELLS-EQUIV rf_tile_$k: std = custom (proven, $(grep -o "[0-9]* \$equiv cells" $B/cells_equiv_$k.log | tail -1))"
	else
		echo "CELLS-EQUIV rf_tile_$k: FAILED (see $B/cells_equiv_$k.log)"
		fail=1
	fi
done
exit $fail
