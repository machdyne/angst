// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_ice40_top: iCE40LP384 top level.
//
// Same interface as the Zufall ASIC: CLK, OUT, STROBE, FAULT, SCL, SDA.
//
// Board requirements:
//   * clk_osc from a dedicated oscillator (any frequency that, after CLKDIV,
//     lies in 0.65..75 MHz; set CONFIG.FWIN for the resulting clock)
//   * FAULT pulled HIGH (external resistor or the host's internal pull-up),
//     so that an unconfigured or unpowered FPGA reads as FAULT
//   * I2C pull-ups on SCL and SDA (host side)
//
// CLKSRC selects the system clock at build time (no clock multiplexer in the
// fabric):
//   0  clk_osc  (pin 19, GBIN3): dedicated oscillator, production
//   1  clk_host (pin 6,  GBIN7): clock from the host, for testing; on a
//      board, put this input behind a 0R resistor that can be removed
// The input that is not selected is left unused.
//
// CLKDIV (1, 2, 4 or 8) divides the selected clock at build time, for boards
// whose oscillator is faster than 75 MHz (e.g. 100 MHz -> CLKDIV = 2 gives
// 50 MHz). The divided clock is a flip-flop output on a global buffer; it is
// the only logic in the input clock domain. The ASIC has no divider.
//
// CHAR = 1 adds the prescaled oscillator signals on CHAR_P1 / CHAR_P2 for
// frequency characterization. Production bitstreams MUST use CHAR = 0: these
// pins expose (coarse) oscillator phase and give an injection path.

`timescale 1ns/1ps
`default_nettype none

module zufall_ice40_top #(
    parameter RO1_STAGES = 5,
    parameter RO2_STAGES = 7,
    parameter CHAR       = 0,
    parameter CLKSRC     = 0,
    parameter CLKDIV     = 1,
    parameter I2C_PULLUP = 0      // 1: internal pull-ups on SCL/SDA (boards
                                  // without I2C, pads left unconnected)
) (
    input  wire clk_osc,      // dedicated oscillator (CLKSRC = 0)
    input  wire clk_host,     // host clock, testing only (CLKSRC = 1)
    output wire out,          // OUT: raw bit
    output wire strobe,       // STROBE: toggles once per bit
    output wire fault,        // FAULT: active high, host-side pull-up
    input  wire scl,
    inout  wire sda,
    output wire char_p1,
    output wire char_p2
);
    // ---------------- system clock (selected at build time) ----------------
    wire clk_in, clk;
    generate
        if (CLKSRC) begin : g_clk_host
            assign clk_in = clk_host;
        end else begin : g_clk_osc
            assign clk_in = clk_osc;
        end

        if (CLKDIV == 1) begin : g_nodiv
            assign clk = clk_in;
        end else begin : g_div
            localparam DB = (CLKDIV == 2) ? 1 : (CLKDIV == 4) ? 2 : 3;
            reg [DB-1:0] div = {DB{1'b0}};
            always @(posedge clk_in) div <= div + 1'b1;
            SB_GB u_gb (.USER_SIGNAL_TO_GLOBAL_BUFFER(div[DB-1]),
                        .GLOBAL_BUFFER_OUTPUT(clk));
        end
    endgenerate

    // ---------------- power-on reset (FPGA only: relies on FF init) ----------------
    reg [1:0] por_cnt = 2'd0;
    wire      por_done = &por_cnt;
    always @(posedge clk)
        if (!por_done) por_cnt <= por_cnt + 1'b1;

    // ---------------- I2C pads ----------------
    wire scl_i, sda_i, sda_oe;
    SB_IO #(.PIN_TYPE(6'b0000_01), .PULLUP(I2C_PULLUP ? 1'b1 : 1'b0)) u_io_scl (
        .PACKAGE_PIN(scl), .D_IN_0(scl_i)
    );
    SB_IO #(.PIN_TYPE(6'b1010_01), .PULLUP(I2C_PULLUP ? 1'b1 : 1'b0)) u_io_sda (
        .PACKAGE_PIN(sda), .OUTPUT_ENABLE(sda_oe), .D_OUT_0(1'b0), .D_IN_0(sda_i)
    );

    // ---------------- oscillators ----------------
    wire ro1, ro2;
    zufall_ro #(.STAGES(RO1_STAGES)) u_ro1 (.en(por_done), .osc(ro1));
    zufall_ro #(.STAGES(RO2_STAGES)) u_ro2 (.en(por_done), .osc(ro2));

    // reserve the rest of each oscillator tile (placement in place.ys)
    zufall_guard #(.N(8 - RO1_STAGES)) u_guard1 ();
    zufall_guard #(.N(8 - RO2_STAGES)) u_guard2 ();

    // ---------------- core ----------------
    wire p1, p2;
    // the characterization build omits the I2C SDA hold (space; lab use)
    zufall_core #(.I2C_HOLD(CHAR ? 0 : 1)) u_core (
        .clk(clk), .arst_n(por_done),
        .ro1(ro1), .ro2(ro2),
        .scl(scl_i), .sda_i(sda_i), .sda_oe(sda_oe),
        .out_bit(out), .out_tgl(strobe), .fault(fault),
        .p1(p1), .p2(p2)
    );

    generate
        if (CHAR) begin : g_char
            assign char_p1 = p1;
            assign char_p2 = p2;
        end else begin : g_nochar
            assign char_p1 = 1'b0;
            assign char_p2 = 1'b0;
        end
    endgenerate
endmodule

`default_nettype wire
