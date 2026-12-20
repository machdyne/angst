// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_prescale: free-running divider in a ring-oscillator clock domain.
//
// Output is the counter MSB, i.e. f_ro / 2^BITS with 50% duty, slow enough to
// be synchronized and edge-counted in the system clock domain.

`timescale 1ns/1ps
`default_nettype none

module zufall_prescale #(
    parameter BITS = 6
) (
    input  wire clk,        // ring oscillator
    input  wire rst_n,      // synchronized to clk
    output wire q
);
    reg [BITS-1:0] cnt;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) cnt <= {BITS{1'b0}};
        else        cnt <= cnt + 1'b1;

    assign q = cnt[BITS-1];
endmodule

`default_nettype wire
