# Angst Rasterfall -- open FPGA
# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Released under the LDOL; see ../LICENSE.md.
#
#   make rtl          generate the fabric RTL for every geometry (tiles: std and custom)
#   CELLS=std|custom  tile implementation for tests and builds (default std)
#   make test         configuration-port test, end-to-end design tests
#                     (simulation + bounded formal equivalence), UART build A,
#                     std/custom tile equivalence (make test CELLS=custom for
#                     the custom-cell models)
#   make ecp5-a       emulation build A bitstream + blink image, needs BOARD
#                     (BOARD=mozart_ml1, lakritz or schoko; see syn/ecp5/*.lpf) (ECP5_GEOM=r2x2 fits
#                     a 25F; r4x4 synthesizes to ~27k LUT4 and does not route yet)

#   make explorer     fabric explorer page (build/explorer)
#   make datasheet

GEOMS   = r2x2 r4x4 full
DESIGNS = counter comb lfsr addsub count24 add12 ram16 ramtest tristate
# designs checked by simulation only (a full 512-word RAM is too large for
# the bounded proof; ram16 proves the RAM path formally; the miter does not
# take inout pins)
NOEQUIV = ramtest tristate
# designs with a memory: shorter proof (30 cycles of ram16 take ~7 min)
SHORTEQUIV = ram16
SHORTDEPTH = 12
ALLDESIGNS = $(DESIGNS) blink
B       = build
CELLS  ?= std
# RAM block: behavioural (default) or the GF180MCU wrapper (asic/rf_ram_gf180.v + sim model)
RAM     ?= rtl/prims/rf_ram.v
IVFLAGS ?=
PRIMS   = rtl/prims/rf_prims.v $(RAM) rtl/prims/rfc_models.v $(B)/rtl/rasterfall_tiles_$(CELLS).v
GEN     = gen/arch.py gen/rasterfall_gen.py
CYCLES  = 3000
DEPTH   = 30

geom_info = $(shell python3 -c "import sys;sys.path.insert(0,'gen');import arch;a=arch.by_name('$(1)');print('0x%08X'%a.geometry_word(),a.ram_blocks,len(a.io_order()),a.gclk_pins()[0])")

# family targets (top-level make lint / sim / datasheet / clean)
sim: test

lint: rtl
	verilator --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-WIDTHEXPAND \
	  -Wno-UNOPTFLAT -Wno-MULTIDRIVEN -Wno-PINCONNECTEMPTY -DRF_NIO=8 -DRF_GCLK0=7 -DRF_FABRIC=rasterfall_fabric_r2x2 \
	  -Wno-MULTITOP --top-module rasterfall_emu_top syn/ecp5/rasterfall_emu_top.v rtl/emu/rasterfall_uart.v $(PRIMS) \
	  $(B)/rtl/rasterfall_core_r2x2.v $(B)/rtl/rasterfall_fabric_r2x2.v

.PHONY: all lint sim rtl test test-cells test-emu-nopins test-cfg test-designs test-emu-a datasheet ecp5-a ecp5-blink explorer clean
.SECONDARY:

all: rtl

# ---------------------------------------------------------------- RTL
rtl: $(foreach g,$(GEOMS),$(B)/rtl/rasterfall_fabric_$(g).v)
$(B)/rtl/rasterfall_fabric_%.v $(B)/rtl/rasterfall_core_%.v $(B)/rtl/masks_%.hex: $(GEN)
	python3 gen/rasterfall_gen.py --cells custom $* $(B)/rtl
	python3 gen/rasterfall_gen.py --cells std $* $(B)/rtl

# ---------------------------------------------------------------- tests
test: test-cfg test-designs test-pcf test-emu-a test-emu-nopins test-cells

# build A without user pins (Mozart): blink image over UART, LED follows q[1]
test-emu-nopins: rtl $(B)/designs/blink.json
	python3 tools/rf_pnr.py --geom r2x2 --json $(B)/designs/blink.json --top blink --pcf syn/ecp5/blink_r2x2.pcf \
	  --out $(B)/designs/blink_r2x2 > /dev/null
	iverilog -g2005 -DRF_NOPINS -DRF_NIO=8 -DRF_GCLK0=7 -DRF_FABRIC=rasterfall_fabric_r2x2 \
	  -DCFGHEX=\"$(B)/designs/blink_r2x2.cfg.hex\" -o $(B)/tb_nopins.vvp sim/tb_emu_nopins.v \
	  syn/ecp5/rasterfall_emu_top.v rtl/emu/rasterfall_uart.v $(PRIMS) $(B)/rtl/rasterfall_core_r2x2.v \
	  $(B)/rtl/rasterfall_fabric_r2x2.v
	r=$$(vvp -n $(B)/tb_nopins.vvp | grep -E "PASS|FAIL"); echo "$$r"; echo "$$r" | grep -q "^PASS"

# formal equivalence of the std and custom tile implementations
test-cells: rtl
	tools/rf_cells_equiv.sh $(B)

test-cfg: $(foreach g,$(GEOMS),$(B)/rtl/rasterfall_fabric_$(g).v)
	@for g in $(GEOMS); do \
	  set -- `python3 -c "import sys;sys.path.insert(0,'gen');import arch;a=arch.by_name('$$g');print('0x%08X'%a.geometry_word(),a.ram_blocks,len(a.io_order()))"`; \
	  iverilog -g2005 $(IVFLAGS) -DFABRIC=rasterfall_fabric_$$g -DMASKS=\"$(B)/rtl/masks_$$g.hex\" -DGEOM=32\'h$${1#0x} -DNRAM=$$2 -DNIO=$$3 \
	    -o $(B)/tb_cfg_$$g sim/tb_cfg.v $(PRIMS) $(B)/rtl/rasterfall_core_$$g.v $(B)/rtl/rasterfall_fabric_$$g.v || exit 1; \
	  r=$$(vvp -n $(B)/tb_cfg_$$g | grep -E "PASS|FAIL"); echo "$$r"; echo "$$r" | grep -q "^PASS" || exit 1; done

$(B)/designs/%.json: sim/designs/%.v syn/synth_rasterfall.ys syn/rf_map.v syn/rf_arith.v syn/rf_brams.txt syn/rf_brams_map.v syn/rf_cells.v
	@mkdir -p $(B)/designs
	yosys -q -l $(B)/designs/$*.ylog -p "read_verilog $<; hierarchy -top $*; script syn/synth_rasterfall.ys; write_json $@" > /dev/null

$(B)/designs/%_full.bin: $(B)/designs/%.json tools/rf_pnr.py $(GEN)
	python3 tools/rf_pnr.py --geom full --json $< --top $* --out $(B)/designs/$*_full > /dev/null

$(B)/designs/%_r4x4.bin: $(B)/designs/%.json tools/rf_pnr.py $(GEN)
	python3 tools/rf_pnr.py --geom r4x4 --json $< --top $* --out $(B)/designs/$*_r4x4 > /dev/null

test-designs: rtl $(foreach d,$(DESIGNS),$(B)/designs/$(d)_full.bin)
	@for d in $(DESIGNS); do p=$(B)/designs/$${d}_full; \
	  python3 tools/rf_mktb.py $$p $(CYCLES) > $$p.tb.v && \
	  iverilog -g2005 $(IVFLAGS) -o $$p.vvp $$p.tb.v sim/designs/$$d.v $(PRIMS) $(B)/rtl/rasterfall_core_full.v $(B)/rtl/rasterfall_fabric_full.v && \
	  r=$$(vvp -n $$p.vvp | grep -E "PASS|FAIL"); echo "$$r"; echo "$$r" | grep -q "^PASS" || exit 1; \
	  case " $(NOEQUIV) " in *" $$d "*) echo "EQUIV $$d skipped (simulation only)"; continue;; esac; \
	  dd=$(DEPTH); case " $(SHORTEQUIV) " in *" $$d "*) dd=$(SHORTDEPTH);; esac; \
	  CELLS=$(CELLS) tools/rf_equiv.sh sim/designs/$$d.v $$d full $$p $$dd || { echo "EQUIV $$d FAILED"; exit 1; }; done

test-emu-a: rtl $(B)/designs/counter_r4x4.bin
	CELLS=$(CELLS) sim/run_emu_a.sh $(B)

# ---------------------------------------------------------------- ECP5
# BOARD selects syn/ecp5/BOARD.mk (DEVICE, PACKAGE, LPF, CLK_HZ)
ifneq ($(BOARD),)
include syn/ecp5/$(BOARD).mk
endif
ECP5_GEOM ?= r2x2
BAUD ?= 115200
DESIGN ?= counter

ecp5-a: rtl
	@test -n "$(BOARD)" || { echo "set BOARD (see syn/ecp5/*.mk)"; exit 1; }
	@mkdir -p $(B)/ecp5
	set -- $(call geom_info,$(ECP5_GEOM)); \
	yosys -q -l $(B)/ecp5/a.ylog -p "read_verilog $(EXTRA_DEFS) -DRF_NIO=$$3 -DRF_GCLK0=$$4 -DRF_FABRIC=rasterfall_fabric_$(ECP5_GEOM) \
	  syn/ecp5/rasterfall_emu_top.v rtl/emu/rasterfall_uart.v $(PRIMS) $(B)/rtl/rasterfall_core_$(ECP5_GEOM).v \
	  $(B)/rtl/rasterfall_fabric_$(ECP5_GEOM).v; chparam -set CLK_HZ $(CLK_HZ) -set BAUD $(BAUD) -set DIV $(DIV) -set NPIN $(NPIN) \
	  -set NLED $(NLED) -set LED_INV $(LED_INV) rasterfall_emu_top; \
	  synth_ecp5 -top rasterfall_emu_top -json $(B)/ecp5/a.json"
	nextpnr-ecp5 --$(DEVICE) --package $(PACKAGE) --json $(B)/ecp5/a.json --lpf $(LPF) --freq 48 \
	  --ignore-loops --timing-allow-fail --textcfg $(B)/ecp5/a.config
	ecppack $(B)/ecp5/a.config $(B)/ecp5/rasterfall_a_$(BOARD)$(if $(filter 115200,$(BAUD)),,_$(BAUD)).bit
	$(MAKE) ecp5-blink

# image of the blink smoke test for build A (r2x2)
ecp5-blink: $(B)/designs/blink.json
	python3 tools/rf_pnr.py --geom r2x2 --json $< --top blink --pcf syn/ecp5/blink_r2x2.pcf --out $(B)/ecp5/blink_r2x2

# ---------------------------------------------------------------- explorer
explorer: $(foreach d,$(DESIGNS) blink,$(B)/designs/$(d)_full.bin)
	python3 tools/rf_pnr.py --geom r2x2 --json $(B)/designs/blink.json --top blink --pcf syn/ecp5/blink_r2x2.pcf \
	  --out $(B)/designs/blink_r2x2 > /dev/null
	python3 tools/rf_explore.py $(B)/explorer $(foreach d,$(DESIGNS) blink,$(B)/designs/$(d)_full.route.json) \
	  $(B)/designs/blink_r2x2.route.json

# ---------------------------------------------------------------- datasheet
DATASHEET_SRC = doc/datasheet/rasterfall.tex ../doc/latex/lslogo.tex
datasheet: $(B)/angst-rasterfall-datasheet.pdf
$(B)/angst-rasterfall-datasheet.pdf: $(DATASHEET_SRC)
	mkdir -p $(B)/datasheet
	cd doc/datasheet && TEXINPUTS=.:../../../doc/latex: latexmk -pdf \
	    -interaction=nonstopmode -halt-on-error \
	    -outdir=../../$(B)/datasheet rasterfall.tex > ../../$(B)/datasheet/latexmk.log
	cp $(B)/datasheet/rasterfall.pdf $@

clean:
	rm -rf $(B)

# ASIC trial (GF180MCU 7-track, OpenROAD): one tile kind at a target utilisation
# make asic-tile KIND=logic UTIL=70 [ASIC_CELLS=std] [DROUTE=1]
KIND ?= logic
UTIL ?= 70
ASIC_CELLS ?= std
asic-tile: rtl
	DROUTE=$(DROUTE) asic/run_tile.sh $(KIND) $(UTIL) $(ASIC_CELLS)
# I/O options from the pcf (-pullup / -schmitt) end up in the right bits
test-pcf: $(B)/designs/counter.json
	python3 tools/rf_pnr.py --geom full --json $< --top counter --pcf sim/pcf/counter_opts.pcf \
	  --out $(B)/designs/counter_opts > /dev/null
	python3 tools/rf_check_io.py $(B)/designs/counter_opts sim/pcf/counter_opts.pcf
.PHONY: test-pcf

.PHONY: asic-tile

# configuration-port test with the GF180MCU RAM wrapper (byte-wide macro,
# cfg_busy / cfg_ready protocol) instead of the behavioural RAM
test-cfg-asic:
	$(MAKE) --no-print-directory test-cfg RAM="asic/rf_ram_gf180.v asic/sim/sram512x8_model.v"
.PHONY: test-cfg-asic

# custom cells with latch configuration rows from GF180MCU standard cells
# (asic/rfc_cfgrow_latch.v), behavioural RAM: configuration and design tests
LATCH_ROWS = CELLS=custom IVFLAGS=-DRF_LATCH_ROWS \
	RAM="rtl/prims/rf_ram.v asic/rfc_cfgrow_latch.v asic/sim/gf180_cells_model.v"
test-latch:
	$(MAKE) --no-print-directory test-cfg test-designs $(LATCH_ROWS)
.PHONY: test-latch
