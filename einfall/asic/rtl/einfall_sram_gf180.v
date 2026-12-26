// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_sram for GF180MCU: 512 x 32 as four 512x8 SRAM macros, one per
// byte lane (gf180mcu_fd_ip_sram__sram512x8m8wm1; the Open Circuit Design
// 3.3 V macro gf180mcu_ocd_ip_sram__sram512x8m8wm1 has the same ports:
// define EINFALL_SRAM_OCD). Same ports and timing as rtl/soc/einfall_sram.v:
// synchronous read, byte write enables. The macros' controls are active low.

`timescale 1ns/1ps
`default_nettype none

`ifdef EINFALL_SRAM_OCD
`define EINFALL_SRAM_MACRO gf180mcu_ocd_ip_sram__sram512x8m8wm1
`else
`define EINFALL_SRAM_MACRO gf180mcu_fd_ip_sram__sram512x8m8wm1
`endif

module einfall_sram (
    input  wire        clk,
    input  wire        en,
    input  wire [8:0]  adr,
    input  wire [3:0]  we,
    input  wire [31:0] wdata,
    output wire [31:0] rdata
);
    genvar i;
    generate
        for (i = 0; i < 4; i = i + 1) begin : g_lane
            `EINFALL_SRAM_MACRO u_ram (
                .CLK(clk), .CEN(~en), .GWEN(~we[i]), .WEN(8'h00),
                .A(adr), .D(wdata[8*i +: 8]), .Q(rdata[8*i +: 8])
            );
        end
    endgenerate
endmodule

`default_nettype wire
