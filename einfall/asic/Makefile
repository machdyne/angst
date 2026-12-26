# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Einfall ASIC trial (open source tools). Run from einfall/:
#   make -f asic/Makefile synth   # Yosys, GF180MCU 7-track cells, 3.3 V
#   make -f asic/Makefile pnr     # OpenROAD: the wafer.space 0.5x0.5 core
# Options: W (CPU datapath width, default 1), SRAM=fd|ocd (default fd),
# CLK_PERIOD in ns (default 30; abc maps for SYN_PERIOD, default 20),
# DROUTE=0 to stop after global routing.

PDK_NAME ?= gf180mcu
PDKS     ?= ../pdks
include $(PDKS)/$(PDK_NAME)/pdk.mk

YOSYS    ?= yowasp-yosys
OPENROAD ?= openroad
W        ?= 1
SRAM     ?= fd
CLK_PERIOD ?= 30
SYN_PERIOD ?= 20
DROUTE   ?= 1

ifeq ($(SRAM),ocd)
SRAM_NAME = gf180mcu_ocd_ip_sram__sram512x8m8wm1
SRAM_DEFS = -DEINFALL_SRAM_OCD
else
SRAM_NAME = gf180mcu_fd_ip_sram__sram512x8m8wm1
SRAM_DEFS =
endif
SRAM_DIR = $(PDK_DIR)/libs.ref/gf180mcu_ocd_ip_sram
SRAM_LEF = $(SRAM_DIR)/lef/$(SRAM_NAME).lef
SRAM_LIB = $(SRAM_DIR)/lib/$(SRAM_NAME)__$(CORNER).lib

B = build/asic/w$(W)_$(SRAM)
SRC = ../zufall/rtl/prim/generic/zufall_sync.v ../zufall/rtl/prim/generic/zufall_rst_sync.v \
      ../zufall/rtl/core/zufall_prescale.v ../zufall/rtl/core/zufall_ero.v \
      ../zufall/rtl/core/zufall_health.v ../zufall/rtl/core/zufall_freqmon.v \
      ../zufall/rtl/core/zufall_clkmon.v ../zufall/rtl/core/zufall_engine.v \
      ../zufall/rtl/prim/$(PDK_NAME)/zufall_ro.v \
      rtl/nudel/nudel_regfile.v rtl/nudel/nudel_rvc.v rtl/nudel/nudel_core.v \
      $(filter-out rtl/soc/einfall_sram.v,$(wildcard rtl/soc/*.v)) \
      asic/rtl/einfall_sram_gf180.v asic/rtl/einfall_asic.v
DONTUSE = $(foreach c,$(shell cat $(PDKS)/$(PDK_NAME)/synth_exclude.cells 2>/dev/null),-dont_use $(c))

export PDK_ROOT PDK SCL LIB_TT TECH_LEF CELL_LEF CLK_PERIOD PDK_NAME PDKS SRAM_NAME SRAM_LEF SRAM_LIB DROUTE
export EF_B = $(B)

.PHONY: synth pnr
synth: $(B)/einfall_asic.syn.v
$(B)/einfall_asic.syn.v: $(SRC) asic/scripts/synth.ys.in
	mkdir -p $(B)
	sed -e 's|@LIB@|$(LIB_TT)|g' -e 's|@SRAM_LIB@|$(SRAM_LIB)|g' -e 's|@SRC@|$(SRC)|' \
	    -e 's|@DEFS@|$(SRAM_DEFS)|' -e 's|@W@|$(W)|' -e 's|@B@|$(B)|g' \
	    -e 's|@SCL@|$(SCL)|g' -e 's|@PERIOD_PS@|$(shell echo $$(($(SYN_PERIOD) * 1000)))|' \
	    -e 's|@DONTUSE@|$(DONTUSE)|g' asic/scripts/synth.ys.in > $(B)/synth.ys
	$(YOSYS) -q -l $(B)/synth.log -s $(B)/synth.ys
	@grep -E "Chip area|cells$$" $(B)/synth_stat.txt | tail -2

pnr: $(B)/einfall_asic.def
$(B)/einfall_asic.def: $(B)/einfall_asic.syn.v asic/scripts/pnr.tcl asic/scripts/einfall_asic.sdc $(PDKS)/$(PDK_NAME)/pdk.tcl
	$(OPENROAD) -exit -no_init asic/scripts/pnr.tcl > $(B)/pnr.log 2>&1; grep "^EINFALL" $(B)/pnr.log; test -f $@
	@rm -f route.guide
