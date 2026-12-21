# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
# Zufall build. Tools default to the native names; for YoWASP use e.g.
#   make YOSYS=yowasp-yosys NEXTPNR=yowasp-nextpnr-ice40 ICEPACK=yowasp-icepack
YOSYS     ?= yosys
NEXTPNR   ?= nextpnr-ice40
ICEPACK   ?= icepack
IVERILOG  ?= iverilog
VVP       ?= vvp
VERILATOR ?= verilator

# board: default (generic LP384, syn/ice40/zufall_lp384_qn32.pcf) or winzig (Machdyne Winzig,
# 100 MHz oscillator on pin 29, divided by 2)
BOARD ?= default
ifeq ($(BOARD),winzig)
PCF    ?= syn/ice40/zufall_winzig.pcf
CLKDIV ?= 2
endif
# Machdyne Zwölf LS20 (48 MHz on pin 30; no I2C: only four GPIOs)
ifeq ($(BOARD),ls20)
PCF    ?= syn/ice40/zufall_ls20.pcf
I2C_PULLUP ?= 1
endif
I2C_PULLUP ?= 0
PCF   ?= syn/ice40/zufall_lp384_qn32.pcf
# system clock source: osc (dedicated oscillator, production) or host (testing)
CLKSRC ?= osc
CLKSRC_N = $(if $(filter host,$(CLKSRC)),1,0)
# build-time clock divider for fast board oscillators: 1, 2, 4 or 8
CLKDIV ?= 1
SEED  ?= 1
FREQ  ?= 50
PNR_FLAGS = --lp384 --package qn32 --pcf $(PCF) --ignore-loops --freq $(FREQ)

CORE_SRC = rtl/prim/generic/zufall_sync.v rtl/prim/generic/zufall_rst_sync.v \
           rtl/core/zufall_prescale.v rtl/core/zufall_ero.v rtl/core/zufall_health.v \
           rtl/core/zufall_freqmon.v rtl/core/zufall_i2c.v rtl/core/zufall_clkmon.v rtl/core/zufall_engine.v rtl/core/zufall_core.v
ICE40_SRC = rtl/prim/ice40/zufall_ro.v rtl/prim/ice40/zufall_guard.v rtl/top/zufall_ice40_top.v

.PHONY: all lint sim bit char seeds asic-estimate datasheet clean
all: lint sim bit

build:
	mkdir -p build

lint:
	$(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME --top-module zufall_core $(CORE_SRC)

sim: | build
	sh sim/run.sh

syn/ice40/place.ys: tools/gen_place.py
	python3 tools/gen_place.py 5 7 > $@

build/zufall.json: $(CORE_SRC) $(ICE40_SRC) syn/ice40/synth.ys syn/ice40/place.ys FORCE | build
	sed 's/^synth_ice40 /chparam -set CLKSRC $(CLKSRC_N) -set CLKDIV $(CLKDIV) -set I2C_PULLUP $(I2C_PULLUP) zufall_ice40_top\nsynth_ice40 /' \
	    syn/ice40/synth.ys > build/synth.ys
	$(YOSYS) -q -l build/synth.log -s build/synth.ys

FORCE:

build/zufall.asc: build/zufall.json $(PCF)
	$(NEXTPNR) $(PNR_FLAGS) --seed $(SEED) --json $< --asc $@ \
	    --report build/report.json -l build/pnr.log

build/zufall_lp384.bin: build/zufall.asc
	$(ICEPACK) $< $@

bit: build/zufall_lp384.bin
	@grep -m1 "ICESTORM_LC:" build/pnr.log
	@grep "Max frequency" build/pnr.log | tail -3

# characterization bitstream (CHAR=1: prescaled oscillators on CHAR_P1/P2).
# NEVER burn this one into NVCM.
char: | build
	sed 's/^synth_ice40 /chparam -set CHAR 1 -set CLKSRC $(CLKSRC_N) -set CLKDIV $(CLKDIV) -set I2C_PULLUP $(I2C_PULLUP) zufall_ice40_top\nsynth_ice40 /; s|build/zufall.json|build/zufall_char.json|' \
	    syn/ice40/synth.ys > build/char.ys
	$(YOSYS) -q -l build/synth_char.log -s build/char.ys
	# nearly full device: try placer seeds until one routes (lab build only)
	@rm -f build/zufall_char.asc
	@s=$(SEED); while [ $$s -lt $$(($(SEED) + 20)) ]; do \
	    if $(NEXTPNR) $(PNR_FLAGS) --seed $$s --json build/zufall_char.json \
	        --asc build/zufall_char.asc -l build/pnr_char.log -q; then \
	        echo "char: routed with seed $$s"; break; fi; \
	    s=$$((s + 1)); done; [ -f build/zufall_char.asc ]
	@grep -m1 "ICESTORM_LC:" build/pnr_char.log
	$(ICEPACK) build/zufall_char.asc build/zufall_lp384_char.bin

# placement robustness: route with 100 placer seeds, report worst fmax
seeds: build/zufall.json
	sh tools/seed_sweep.sh "$(NEXTPNR)" "$(PNR_FLAGS)" 100

# technology-independent gate count of the core (the ASIC uses the production
# configuration, exactly as in the gateware)
asic-estimate: | build
	$(YOSYS) -q -p "read_verilog -defer -noautowire $(CORE_SRC); \
	    synth -flatten -top zufall_core; abc -g cmos2; opt_clean; \
	    tee -o build/asic_stat.txt stat -tech cmos"
	@grep -E "cells|DFF|NAND|NOR|NOT|transistors" build/asic_stat.txt

clean:
	rm -rf build

# provisional datasheet (LaTeX) -> build/angst-zufall-datasheet.pdf
DATASHEET_SRC = doc/datasheet/zufall.tex ../doc/latex/lslogo.tex doc/datasheet/pinouts.tex
datasheet: build/angst-zufall-datasheet.pdf
build/datasheet/lp384_pins.tex: $(PCF) tools/pcf2tex.py | build
	mkdir -p build/datasheet
	python3 tools/pcf2tex.py $(PCF) > $@
build/angst-zufall-datasheet.pdf: $(DATASHEET_SRC) build/datasheet/lp384_pins.tex
	cd doc/datasheet && TEXINPUTS=.:../../build/datasheet:../../../doc/latex: latexmk -pdf \
	    -interaction=nonstopmode -halt-on-error \
	    -outdir=../../build/datasheet zufall.tex > ../../build/datasheet/latexmk.log
	cp build/datasheet/zufall.pdf $@
