// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_asic: the Einfall core block for GF180MCU, as it sits inside the
// wafer.space padframe (0.5 x 0.5 slot). Ports are the core-side signals of
// the pads Einfall uses (clk, rst_n, bidir_0..7); pads Einfall does not use
// are tied off in the chip top, outside this block.
//
//   bidir_0 A     open drain (out 0, oe = pull low), Schmitt input
//   bidir_1 B     open drain, Schmitt input
//   bidir_2 C     GPIO with pull-up / pull-down
//   bidir_3 D     GPIO with pull-up / pull-down
//   bidir_4 MCS   output
//   bidir_5 MSCK  output
//   bidir_6 MOSI  output
//   bidir_7 MISO  input
//
// Contains: einfall_soc, the 2 KB SRAM as four 512x8 macros
// (asic/rtl/einfall_sram_gf180.v) and Zufall's two ring oscillators.
// Not yet included: the trimmable system oscillator and its clock switch
// (the SoC's trim / clock-select outputs are unused in this build).

`timescale 1ns/1ps
`default_nettype none

module einfall_asic #(
    parameter W = 1
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       a_in,
    output wire       a_oe,
    input  wire       b_in,
    output wire       b_oe,
    input  wire [1:0] cd_in,
    output wire [1:0] cd_out,
    output wire [1:0] cd_oe,
    output wire [1:0] cd_pu,
    output wire [1:0] cd_pd,
    output wire       mcs_n,
    output wire       msck,
    output wire       mosi,
    input  wire       miso
);
    wire zro1, zro2;
    zufall_ro #(.STAGES(45)) u_ro1 (.en(rst_n), .osc(zro1));
    zufall_ro #(.STAGES(63)) u_ro2 (.en(rst_n), .osc(zro2));

    einfall_soc #(.W(W), .REV(8'h01)) u_soc (
        .clk(clk), .rst_n(rst_n),
        .scl_i(a_in), .sda_i(b_in), .scl_oe(a_oe), .sda_oe(b_oe),
        .mcs_n(mcs_n), .msck(msck), .mosi(mosi), .miso(miso),
        .cd_oe(cd_oe), .cd_o(cd_out), .cd_pu(cd_pu), .cd_pd(cd_pd), .cd_i(cd_in),
        .zro1(zro1), .zro2(zro2)
    );
endmodule

`default_nettype wire
