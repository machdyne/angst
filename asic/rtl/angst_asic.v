// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// angst_asic: ASIC top level (core macro), technology independent apart
// from angst_ro, which comes from the PDK directory (pdks/<pdk>/rtl).
//
// This is the Angst core as a hard macro with digital pins. Not included
// (see asic/README.md):
//   * a power-on reset: rst_n is an input here; the GF180MCU open PDK has no
//     POR cell
//   * the pad ring (I/O cells, ESD)
//
// The logic is the production configuration of the gateware (HAS_LOW = 0),
// with VERSION[7:4] = REV (1 = silicon revision A).

`default_nettype none

module angst_asic #(
    parameter RO1_STAGES = 45,
    parameter RO2_STAGES = 63,
    parameter [3:0] REV  = 4'h1
) (
    input  wire clk,          // CLK
    input  wire rst_n,        // power-on reset (from a POR cell in the device)
    output wire out,          // OUT
    output wire strobe,       // STROBE
    output wire fault,        // FAULT
    input  wire scl,          // SCL (from input pad)
    input  wire sda_i,        // SDA (from bidirectional pad)
    output wire sda_oe        // SDA pad: 1 = drive low (open drain)
);
    wire ro1, ro2;
    angst_ro #(.STAGES(RO1_STAGES)) u_ro1 (.en(rst_n), .osc(ro1));
    angst_ro #(.STAGES(RO2_STAGES)) u_ro2 (.en(rst_n), .osc(ro2));

    /* verilator lint_off PINCONNECTEMPTY */
    angst_core #(.HAS_LOW(0), .REV(REV)) u_core (
        .clk(clk), .arst_n(rst_n),
        .ro1(ro1), .ro2(ro2),
        .scl(scl), .sda_i(sda_i), .sda_oe(sda_oe),
        .out_bit(out), .out_tgl(strobe), .fault(fault),
        .p1(), .p2()
    );
    /* verilator lint_on PINCONNECTEMPTY */
endmodule

`default_nettype wire
