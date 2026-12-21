# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Zufall ASIC flow (open source tools). Run from this IP's directory (zufall/):
#   make -f asic/Makefile synth     # Yosys with the PDK's standard cells
#   make -f asic/Makefile pnr       # OpenROAD: floorplan .. detailed route
#   make -f asic/Makefile gds       # Magic: GDS
#   make -f asic/Makefile drc lvs   # Magic DRC, Magic extraction + Netgen LVS
#   make -f asic/Makefile all
# Select the PDK with PDK_NAME (directory under the shared ../pdks/), default
# gf180mcu.

PDK_NAME ?= gf180mcu
PDKS     ?= ../pdks
include $(PDKS)/$(PDK_NAME)/pdk.mk

YOSYS    ?= yowasp-yosys
OPENROAD ?= openroad
MAGIC    ?= magic
NETGEN   ?= netgen

# system-clock constraint for synthesis and STA (ns): 50 MHz
CLK_PERIOD ?= 20

B = build/asic
CORE_SRC = rtl/prim/generic/zufall_sync.v rtl/prim/generic/zufall_rst_sync.v \
           rtl/core/zufall_prescale.v rtl/core/zufall_ero.v rtl/core/zufall_health.v \
           rtl/core/zufall_freqmon.v rtl/core/zufall_i2c.v rtl/core/zufall_clkmon.v \
           rtl/core/zufall_engine.v rtl/core/zufall_core.v
ASIC_SRC = rtl/prim/$(PDK_NAME)/zufall_ro.v asic/rtl/zufall_asic.v
DONTUSE  = $(foreach c,$(shell cat $(PDKS)/$(PDK_NAME)/synth_exclude.cells 2>/dev/null),-dont_use $(c))

export PDK_ROOT PDK SCL LIB_TT TECH_LEF CELL_LEF CELL_GDS CELL_SPICE MAGICRC NETGEN_SETUP CLK_PERIOD PDK_NAME PDKS

.PHONY: all synth pnr gds drc lvs clean
all: synth pnr gds drc lvs

$(B):
	mkdir -p $(B)

synth: $(B)/zufall_asic.syn.v
$(B)/zufall_asic.syn.v: $(CORE_SRC) $(ASIC_SRC) asic/scripts/synth.ys.in | $(B)
	sed -e 's|@LIB@|$(LIB_TT)|g' -e 's|@SRC@|$(CORE_SRC) $(ASIC_SRC)|' \
	    -e 's|@SCL@|$(SCL)|g' -e 's|@PERIOD_PS@|$(shell echo $$(($(CLK_PERIOD) * 1000)))|' \
	    -e 's|@DONTUSE@|$(DONTUSE)|g' asic/scripts/synth.ys.in > $(B)/synth.ys
	$(YOSYS) -q -l $(B)/synth.log -s $(B)/synth.ys
	@grep -E "Chip area|Number of cells" $(B)/synth_stat.txt | tail -2

pnr: $(B)/zufall_asic.def
$(B)/zufall_asic.def: $(B)/zufall_asic.syn.v asic/scripts/pnr.tcl asic/scripts/zufall_asic.sdc $(PDKS)/$(PDK_NAME)/pdk.tcl
	$(OPENROAD) -exit -no_init asic/scripts/pnr.tcl 2>&1 | tee $(B)/pnr.log | grep -E "^(\[|ZUFALL)" | grep -vE "^\[(INFO|WARNING) (ODB|IFP|PPL|TAP|PDN|GPL|DPL|GRT|DRT|CTS|RSZ|STA)" ; test -f $@
	@# some OpenROAD versions also write the routing guides to the working directory
	@rm -f route.guide

gds: $(B)/zufall_asic.gds
$(B)/zufall_asic.gds: $(B)/zufall_asic.def asic/scripts/gds.tcl
	$(MAGIC) -dnull -noconsole -rcfile $(MAGICRC) asic/scripts/gds.tcl > $(B)/gds.log 2>&1; test -f $@

drc: $(B)/zufall_asic.gds
	$(MAGIC) -dnull -noconsole -rcfile $(MAGICRC) asic/scripts/drc.tcl > $(B)/drc.log 2>&1
	@grep -E "ZUFALL" $(B)/drc.log

lvs: $(B)/zufall_asic.gds
	$(MAGIC) -dnull -noconsole -rcfile $(MAGICRC) asic/scripts/extract.tcl > $(B)/extract.log 2>&1
	rm -f $(B)/*.ext
	$(NETGEN) -batch source asic/scripts/lvs.tcl > $(B)/lvs.log 2>&1 || true
	@grep -E "Netlists match|Netlists do not match|Final result" $(B)/lvs.rpt | tail -3

clean:
	rm -rf $(B)
