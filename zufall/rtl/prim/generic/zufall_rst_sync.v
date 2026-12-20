// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_rst_sync: asynchronous-assert, synchronous-deassert reset bridge.
//
// One instance per clock domain. Technology-independent.

`timescale 1ns/1ps
`default_nettype none

module zufall_rst_sync (
    input  wire clk,
    input  wire arst_n,
    output wire rst_n
);
    reg [1:0] r;

    always @(posedge clk or negedge arst_n)
        if (!arst_n) r <= 2'b00;
        else         r <= {r[0], 1'b1};

    assign rst_n = r[1];
endmodule

`default_nettype wire
