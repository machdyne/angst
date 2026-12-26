#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Bounded formal equivalence: original design vs. the generated fabric
# configured with its image (as constants). Registers without an initial
# value (in the original design: undefined, so any fabric value is allowed)
# start at 0 on both sides; memories are mapped to registers.
#   rf_equiv.sh DESIGN.v TOP GEOMETRY OUT_PREFIX [DEPTH]
set -e
SRC=$1; TOP=$2; G=$3; P=$4; DEPTH=${5:-30}
D=$(dirname "$0")/..
python3 $D/tools/rf_mkbaked.py $P > $P.baked.v
cat > $P.equiv.ys <<YS
read_verilog -DRF_FORMAL $D/rtl/prims/rf_prims.v $D/rtl/prims/rf_ram.v $D/rtl/prims/rfc_models.v $D/build/rtl/rasterfall_tiles_${CELLS:-std}.v $D/build/rtl/rasterfall_core_$G.v $P.baked.v
read_verilog $SRC
hierarchy -check
proc
flatten
memory -nomap
opt_clean
memory_map
opt_expr -mux_undef
opt_clean -purge
opt -fast
clk2fflogic
miter -equiv -flatten -make_assert $TOP baked_$TOP miter
hierarchy -top miter
opt -fast
sat -verify -prove-asserts -set-init-zero -seq $DEPTH miter
YS
yosys -q -l $P.equiv.log $P.equiv.ys > /dev/null
grep -q "SAT proof finished - no model found: SUCCESS" $P.equiv.log && echo "EQUIV $TOP on $G: $DEPTH cycles, SUCCESS"
