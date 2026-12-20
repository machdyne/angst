// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_guard (iCE40): inert logic cells used to reserve the remaining cells
// of each ring-oscillator tile, so that the placer cannot put system-clock
// logic (and its switching noise) next to the oscillators.
//
// Each cell is a constant LUT with tied-off inputs and no load. Placement is
// fixed in syn/ice40/place.ys. Not needed in an ASIC (use a placement
// blockage / guard ring around the oscillator instead).

`timescale 1ns/1ps
`default_nettype none

module zufall_guard #(
    parameter N = 1
);
    genvar i;
    generate
        for (i = 0; i < N; i = i + 1) begin : g
            (* keep *) wire o;
            (* keep *)
            SB_LUT4 #(.LUT_INIT(16'h0000)) u_lut (
                .I0(1'b0), .I1(1'b0), .I2(1'b0), .I3(1'b0), .O(o)
            );
        end
    endgenerate
endmodule

`default_nettype wire
