// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_ro (iCE40): gated ring oscillator built from explicitly instantiated
// SB_LUT4 cells so that synthesis cannot merge or remove stages.
//
//   stage 0       : NAND(en, feedback)   (the single inversion)
//   stages 1..N-1 : buffers              (delay only)
//
// The loop therefore has exactly one inversion and oscillates whenever en=1.
// Oscillation frequency is set by LUT and routing delay, so the physical
// placement of every stage MUST be fixed (see syn/ice40/place.tcl); otherwise
// each rebuild produces a different noise source.
//
// ASIC: replace with a standard-cell NAND2 + buffer/inverter chain marked
// dont_touch, hand-placed, with the same port list.

`timescale 1ns/1ps
`default_nettype none

module zufall_ro #(
    parameter STAGES = 3          // total cells in the loop, >= 1
) (
    input  wire en,
    output wire osc
);
    wire [STAGES-1:0] n;          // n[i] is the output of stage i

    (* keep *)
    SB_LUT4 #(.LUT_INIT(16'h7777)) u_stage0 (      // ~(I0 & I1)
        .I0(en), .I1(n[STAGES-1]), .I2(1'b0), .I3(1'b0), .O(n[0])
    );

    genvar i;
    generate
        for (i = 1; i < STAGES; i = i + 1) begin : g_stage
            (* keep *)
            SB_LUT4 #(.LUT_INIT(16'hAAAA)) u_buf (  // O = I0
                .I0(n[i-1]), .I1(1'b0), .I2(1'b0), .I3(1'b0), .O(n[i])
            );
        end
    endgenerate

    assign osc = n[STAGES-1];
endmodule

`default_nettype wire
