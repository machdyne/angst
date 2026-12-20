#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
# Route build/zufall.json with N placer seeds; report successes, utilization
# and the worst-case fmax per clock domain.
#   usage: seed_sweep.sh NEXTPNR "PNR_FLAGS" N
NEXTPNR=$1
FLAGS=$2
N=${3:-100}
out=build/seed_sweep.txt
: > "$out"
ok=0
s=1
while [ "$s" -le "$N" ]; do
    if $NEXTPNR $FLAGS --seed "$s" --json build/zufall.json -q -l build/seed.log >/dev/null 2>&1; then
        ok=$((ok + 1))
        grep "Max frequency" build/seed.log | tail -3 |
            sed -E "s/.*'([a-z0-9_]+)[^']*': ([0-9.]+) MHz.*/\1 \2/" >> "$out"
        grep -m1 "ICESTORM_LC:" build/seed.log | awk '{print "LC", $3}' >> "$out"
    fi
    s=$((s + 1))
done
echo "routed $ok/$N seeds"
awk '$1 != "LC" { if (!($1 in m) || $2 < m[$1]) m[$1] = $2; t[$1] += $2; n[$1]++ }
     $1 == "LC" { lc[$2]++ }
     END {
        for (k in m) printf "  %-8s worst %6.1f MHz   mean %6.1f MHz\n", k, m[k], t[k] / n[k];
        for (k in lc) printf "  logic cells %s384 in %d seeds\n", k, lc[k];
     }' "$out"
