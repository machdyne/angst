#!/bin/sh
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
# Emulation build A test (UART load of the counter image on r4x4).
set -e
B=${1:-build}
P=$B/designs/counter_r4x4.pins.json
eval "$(python3 - "$P" <<'PY'
import json, sys
sys.path.insert(0, "gen")
import arch
p = json.load(open(sys.argv[1]))["ports"]
a = arch.by_name("r4x4")
print("QB='{%s}'" % ",".join("io[%d]" % p["q[%d]" % i]["io"] for i in range(7, -1, -1)))
print("EN=%d RST=%d NIO=%d G0=%d" % (p["en"]["io"], p["rst"]["io"], len(a.io_order()), a.gclk_pins()[0]))
PY
)"
iverilog -g2005 -DRF_NIO=$NIO -DRF_GCLK0=$G0 -DRF_FABRIC=rasterfall_fabric_r4x4 \
  -DCFGHEX=\"$B/designs/counter_r4x4.cfg.hex\" -DIO_EN=$EN -DIO_RST=$RST -DQBITS="$QB" \
  -o $B/tb_emu_a.vvp sim/tb_emu_a.v syn/ecp5/rasterfall_emu_top.v rtl/emu/rasterfall_uart.v \
  sim/designs/counter.v rtl/prims/rf_prims.v rtl/prims/rf_ram.v rtl/prims/rfc_models.v $B/rtl/rasterfall_tiles_${CELLS:-std}.v $B/rtl/rasterfall_core_r4x4.v $B/rtl/rasterfall_fabric_r4x4.v
r=$(vvp -n $B/tb_emu_a.vvp | grep -E "PASS|FAIL"); echo "$r"; echo "$r" | grep -q "^PASS"
