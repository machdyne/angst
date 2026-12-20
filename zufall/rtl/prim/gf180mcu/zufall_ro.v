// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_ro: ring oscillator for GF180MCU (gf180mcu_fd_sc_mcu7t5v0).
//
// Same interface as rtl/prim/ice40/zufall_ro.v. One NAND2 (enable) and
// STAGES-1 inverters form the loop; STAGES must be odd so that the loop
// inverts. A separate buffer drives the oscillator output, so that clock-tree
// buffering and the loads of the sampling logic never touch the loop itself.
//
// All cells are instantiated directly and kept: synthesis must not optimize
// the loop, and the physical flow marks these instances dont_touch.
//
// Estimated frequency (3.3 V, typical, ~0.11 ns per stage with wiring):
// f ~= 1 / (2 * STAGES * 0.11 ns), e.g. 45 stages ~ 100 MHz, 63 ~ 72 MHz.
// Corners spread this by roughly 0.6x (slow) to 1.6x (fast); confirm with
// post-layout simulation before relying on these numbers.

`default_nettype none

module zufall_ro #(
    parameter STAGES = 45         // total inverting stages in the loop (odd)
) (
    input  wire en,
    output wire osc
);
    wire [STAGES-1:0] n;          // n[i] is the output of stage i

    (* keep *)
    gf180mcu_fd_sc_mcu7t5v0__nand2_1 u_nand (
        .A1(en), .A2(n[STAGES-1]), .ZN(n[0])
    );

    genvar i;
    generate
        for (i = 1; i < STAGES; i = i + 1) begin : g_stage
            (* keep *)
            gf180mcu_fd_sc_mcu7t5v0__inv_1 u_inv (.I(n[i-1]), .ZN(n[i]));
        end
    endgenerate

    (* keep *)
    gf180mcu_fd_sc_mcu7t5v0__buf_2 u_out (.I(n[STAGES-1]), .Z(osc));
endmodule

`default_nettype wire
