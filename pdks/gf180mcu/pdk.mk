# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# GF180MCU (open PDK via open_pdks), variant D, 7-track 5 V standard cells
# characterized at 3.3 V. Install the PDK with pdks/gf180mcu/install.sh or
# point PDK_ROOT at an existing installation.

PDK_ROOT ?= /opt/pdk/share/pdk
PDK      ?= gf180mcuD
SCL      ?= gf180mcu_fd_sc_mcu7t5v0
CORNER   ?= tt_025C_3v30

PDK_DIR   = $(PDK_ROOT)/$(PDK)
SCL_DIR   = $(PDK_DIR)/libs.ref/$(SCL)
LIB_TT    = $(SCL_DIR)/lib/$(SCL)__$(CORNER).lib
TECH_LEF  = $(SCL_DIR)/techlef/$(SCL)__nom.tlef
CELL_LEF  = $(SCL_DIR)/lef/$(SCL).lef
CELL_GDS  = $(SCL_DIR)/gds/$(SCL).gds
CELL_SPICE = $(SCL_DIR)/spice/$(SCL).spice
MAGICRC   = $(PDK_DIR)/libs.tech/magic/$(PDK).magicrc
NETGEN_SETUP = $(PDK_DIR)/libs.tech/netgen/$(PDK)_setup.tcl
