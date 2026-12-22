// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_sram: 2 KB SRAM, 512 x 32, one port, byte write enables,
// synchronous read. Behavioural: block RAM on FPGAs; the SRAM macro on the
// ASIC replaces this module.

`timescale 1ns/1ps
`default_nettype none

module einfall_sram (
    input  wire        clk,
    input  wire        en,
    input  wire [8:0]  adr,
    input  wire [3:0]  we,
    input  wire [31:0] wdata,
    output reg  [31:0] rdata
);
    reg [31:0] mem [0:511];
`ifdef EINFALL_SIM
    integer i;
    initial for (i = 0; i < 512; i = i + 1) mem[i] = 32'd0;
`endif
    always @(posedge clk)
        if (en) begin
            if (we[0]) mem[adr][7:0]   <= wdata[7:0];
            if (we[1]) mem[adr][15:8]  <= wdata[15:8];
            if (we[2]) mem[adr][23:16] <= wdata[23:16];
            if (we[3]) mem[adr][31:24] <= wdata[31:24];
            rdata <= mem[adr];
        end
endmodule

`default_nettype wire
