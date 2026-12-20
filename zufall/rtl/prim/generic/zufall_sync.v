// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_sync: two-flop synchronizer for asynchronous single-bit signals.
//
// Technology-independent. In an ASIC flow, replace this module with the
// library's dedicated synchronizer cell (or mark both flops dont_touch and
// keep them adjacent). Each bit is synchronized independently, so W>1 is only
// safe for quasi-static or individually-meaningful bits.

`timescale 1ns/1ps
`default_nettype none

module zufall_sync #(
    parameter         W  = 1,
    parameter [W-1:0] RV = {W{1'b0}}      // value held during reset
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire [W-1:0] d,
    output wire [W-1:0] q
);
    reg [W-1:0] s1, s2;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            s1 <= RV;
            s2 <= RV;
        end else begin
            s1 <= d;
            s2 <= s1;
        end

    assign q = s2;
endmodule

`default_nettype wire
