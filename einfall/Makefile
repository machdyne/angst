# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# Angst Einfall (draft).
#   make lint       Verilator lint of the Nudel core at every datapath width
#   make sim        Nudel tests (debug port, sim/test) against the reference model
#   make sim-soc    SoC tests: boot from SPI F-RAM, SRAM-only over I2C,
#                   programming through the loader (sim/soc)
#   make lint-soc   Verilator lint of the SoC
#   make ml1        gateware for the Mozart ML1 (ECP5 45F; ML1_REV=v1 or v2): build/ml1/einfall_ml1.bit,
#                   the SPI memory preloaded with IMAGE (default: Machdyne BASIC)
#   make sim-arch ARCH_TEST=<riscv-arch-test checkout, tag 3.9.1>
#                   the same plus the RISC-V architecture tests
#   make nudel-size LUT/flip-flop estimate for the iCE40 (Yosys)
#   make datasheet  draft datasheet -> build/angst-einfall-datasheet.pdf
#   make diagram    block diagram -> doc/block-diagram.pdf and .png
# Tools default to the native names; for YoWASP: YOSYS=yowasp-yosys
YOSYS     ?= yosys
VERILATOR ?= verilator
NEXTPNR_ECP5 ?= nextpnr-ecp5
ECPPACK   ?= ecppack
WIDTHS    ?= 1 2 4 8 16

NUDEL_SRC = rtl/nudel/nudel_regfile.v rtl/nudel/nudel_rvc.v rtl/nudel/nudel_core.v

.PHONY: all lint lint-soc sim sim-soc sim-arch nudel-size datasheet diagram clean ml1 ml1-image
all: lint lint-soc sim sim-soc

lint:
	@for w in $(WIDTHS); do \
	    $(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -GW=$$w \
	        --top-module nudel_core $(NUDEL_SRC) || exit 1; \
	done
	@echo "lint: nudel_core W = $(WIDTHS) clean"

ZUFALL_SRC = $(addprefix ../zufall/rtl/,prim/generic/zufall_sync.v prim/generic/zufall_rst_sync.v \
	core/zufall_prescale.v core/zufall_ero.v core/zufall_health.v core/zufall_freqmon.v \
	core/zufall_clkmon.v core/zufall_engine.v)
SOC_SRC = $(NUDEL_SRC) $(wildcard rtl/soc/*.v) $(ZUFALL_SRC)

lint-soc:
	@for w in 1 4; do \
	    $(VERILATOR) --lint-only -Wall -Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-PINCONNECTEMPTY \
	        -GW=$$w --top-module einfall_soc $(SOC_SRC) || exit 1; \
	done
	@echo "lint: einfall_soc clean"

sim:
	python3 sim/run_tests.py --w $(WIDTHS)

sim-soc:
	python3 sim/soc/run_soc.py --w 1 4

sim-arch:
	@test -n "$(ARCH_TEST)" || { echo "set ARCH_TEST=<riscv-arch-test dir>"; exit 1; }
	python3 sim/run_tests.py --w $(WIDTHS) --arch $(ARCH_TEST)

nudel-size: | build
	@for w in $(WIDTHS); do \
	    $(YOSYS) -q -l build/nudel_w$$w.log -p "read_verilog $(NUDEL_SRC); \
	        chparam -set W $$w nudel_core; synth_ice40 -top nudel_core; stat" > /dev/null || exit 1; \
	    printf "W=%-2s " $$w; \
	    awk '/Printing statistics/{p=NR} {l[NR]=$$0} END{for(i=p;i<=NR;i++) print l[i]}' build/nudel_w$$w.log | \
	        awk '/SB_LUT4/{l=$$1} /SB_CARRY/{c=$$1} /SB_DFF/{f+=$$1} /SB_RAM/{r=$$1} \
	             END{printf "LUT4 %d  carry %d  flip-flops %d  block RAM %d\n", l, c, f, r}'; \
	done

build:
	mkdir -p build

# draft datasheet (not published)
DATASHEET_SRC = doc/datasheet/einfall.tex doc/datasheet/pinout.tex doc/block-diagram.pdf
datasheet: build/angst-einfall-datasheet.pdf
build/angst-einfall-datasheet.pdf: $(DATASHEET_SRC) | build
	mkdir -p build/datasheet
	cd doc/datasheet && TEXINPUTS=.:..:../../../doc/latex: latexmk -pdf \
	    -interaction=nonstopmode -halt-on-error \
	    -outdir=../../build/datasheet einfall.tex > ../../build/datasheet/latexmk.log
	cp build/datasheet/einfall.pdf $@

diagram: doc/block-diagram.pdf doc/block-diagram.png
doc/block-diagram.pdf: doc/block-diagram.tex
	cd doc && pdflatex -interaction=nonstopmode -halt-on-error block-diagram.tex > /dev/null
	rm -f doc/block-diagram.aux doc/block-diagram.log
doc/block-diagram.png: doc/block-diagram.pdf
	pdftoppm -r 150 -png -singlefile $< doc/block-diagram

clean:
	rm -rf build

# ---------------------------------------------------------------- Mozart ML1
ML1_W   ?= 1
ML1_REV ?= v1                   # module PCB: v1 (UART B3/A2) or v2 (UART B4/C4, LED)
ML1_LPF  = fpga/mozart_ml1/mozart_ml1$(if $(filter v1,$(ML1_REV)),v1,).lpf
ML1_DEFS = $(if $(filter v1,$(ML1_REV)),-DEF_ML1V1,)
IMAGE   ?= sw/basic/build/basic.img
ML1_SRC  = $(filter-out rtl/soc/einfall_sram.v rtl/soc/einfall_zufall.v,$(NUDEL_SRC) $(wildcard rtl/soc/*.v)) rtl/soc/einfall_sram.v \
           fpga/einfall_spimem.v fpga/mozart_ml1/einfall_ml1.v

ml1-image: $(IMAGE)
	@mkdir -p build/ml1
	python3 -c "d=open('$(IMAGE)','rb').read(); d+=bytes([255])*(32768-len(d)); open('build/ml1/image.hex','w').writelines('%02x\\n' % b for b in d)"

ml1: ml1-image
	$(YOSYS) -q -l build/ml1/synth.log -p "read_verilog -DSYNTHESIS $(ML1_DEFS) $(ML1_SRC); \
	    read_verilog -lib rtl/soc/einfall_zufall.v; \
	    chparam -set W $(ML1_W) -set INIT \"build/ml1/image.hex\" einfall_ml1; \
	    synth_ecp5 -top einfall_ml1 -json build/ml1/einfall_ml1.json"
	$(NEXTPNR_ECP5) -q -l build/ml1/pnr.log --45k --package CABGA256 \
	    --lpf $(ML1_LPF) --json build/ml1/einfall_ml1.json \
	    --textcfg build/ml1/einfall_ml1.config
	$(ECPPACK) --compress build/ml1/einfall_ml1.config build/ml1/einfall_ml1.bit
	@grep -E "Info: +(TRELLIS_COMB|TRELLIS_FF|DP16KD)|Max frequency" build/ml1/pnr.log | tail -5
