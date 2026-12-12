# Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
# Angst is released under the LDOL; see LICENSE.md.
#
# GF180MCU physical-design settings for asic/scripts/pnr.tcl. File paths come
# from the environment (pdks/gf180mcu/pdk.mk via asic/Makefile). Values follow
# the PDK's own flow configuration (open_pdks gf180mcu/librelane).

set PDK_SITE        GF018hv5v_mcu_sc7
set PDK_TAP         $::env(SCL)__filltie
set PDK_ENDCAP      $::env(SCL)__endcap
set PDK_TAP_DIST    20
set PDK_FILL        [list $::env(SCL)__fillcap_* $::env(SCL)__fill_*]
set PDK_TIEHI       $::env(SCL)__tieh
set PDK_TIELO       $::env(SCL)__tiel
set PDK_CTS_ROOT    $::env(SCL)__clkbuf_16
set PDK_CTS_BUFS    [list $::env(SCL)__clkbuf_2 $::env(SCL)__clkbuf_4 $::env(SCL)__clkbuf_8]
set PDK_DRIVER      $::env(SCL)__inv_1
set PDK_RO_CELLS    [list $::env(SCL)__nand2_1 $::env(SCL)__inv_1 $::env(SCL)__buf_2]

# power: cell pins VDD/VNW to VDD, VSS/VPW to VSS
set PDK_PWR_PINS    {VDD VNW}
set PDK_GND_PINS    {VSS VPW}
set PDK_RAIL_LAYER  Metal1
set PDK_RAIL_WIDTH  0.6
set PDK_VSTRAP      Metal4
set PDK_HSTRAP      Metal5
set PDK_STRAP_WIDTH 1.6
set PDK_STRAP_SPACE 1.7
set PDK_STRAP_PITCH 50

# routing
set PDK_SIG_LAYERS  Metal2-Metal5
set PDK_DRT_BOTTOM  Metal1
set PDK_DRT_TOP     Metal5
set PDK_PIN_HLAYER  Metal3
set PDK_PIN_VLAYER  Metal2

# tracks (tracks.info): layer direction offset pitch
set PDK_TRACKS {
    {Metal1 0.28 0.56} {Metal2 0.28 0.56} {Metal3 0.28 0.56}
    {Metal4 0.28 0.56} {Metal5 0.45 0.90}
}
