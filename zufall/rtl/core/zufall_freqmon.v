// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_freqmon: ring-oscillator frequency monitor (system clock domain).
//
// One counter is time-multiplexed between the two oscillators: window n
// measures RO1, window n+1 measures RO2, and so on. Each window lasts
// 2^(WIN_BITS - 2*fwin) system clocks (CONFIG.FWIN selects the system-clock
// range). A wrong FWIN setting scales the counts by a factor of 4 or more,
// which the bounds report as a frequency fault. At the end of a window the
// count is checked against [FMIN, FMAX] for that oscillator.
//
// A clear in the core resets this module (through rst_n), so that after a
// clear every reported window lies entirely after it.
//
// A stalled oscillator gives a count of 0; one pulled far off its
// characterized frequency fails its bound. Every oscillator is therefore
// checked at least once every two windows. The monitor runs on
// the independent system clock, so it keeps working when an oscillator stops.
//
// Constraint: f_ro / 2^PRESCALE < f_sys / 4 at the highest expected RO
// frequency, so that no prescaled edge is missed.

`timescale 1ns/1ps
`default_nettype none

module zufall_freqmon #(
    parameter WIN_BITS = 13,
    parameter CW       = 8,
    parameter FMIN1    = 16,
    parameter FMAX1    = 250,
    parameter FMIN2    = 16,
    parameter FMAX2    = 250
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          p1,         // prescaled RO1 (asynchronous)
    input  wire          p2,         // prescaled RO2 (asynchronous)
    input  wire [1:0]    fwin,       // window 2^(WIN_BITS-2*fwin) system clocks
    output reg           bad,        // pulse at window end: count out of bounds
    output reg           done1,      // pulse at end of an RO1 window
    output reg           done2,      // pulse at end of an RO2 window
    output wire          htick       // I2C START/STOP timebase
);
    wire s1, s2;
    reg  sel;                        // oscillator being measured (0 = RO1)
    reg  s_d;
    reg [WIN_BITS-1:0] win;
    reg [CW-1:0]       c;

    zufall_sync #(.W(2)) u_sync (.clk(clk), .rst_n(rst_n), .d({p2, p1}), .q({s2, s1}));

    wire s    = sel ? s2 : s1;
    wire edg  = s & ~s_d;
    // CONFIG.FWIN scales the window to the system clock in steps of 4, so
    // that the counts fall inside the fixed bounds for any clock from about
    // 0.65 to 75 MHz (and beyond on an ASIC), with a margin of about 1.65x at
    // the range boundaries for oscillator and clock deviation.
    localparam LB = WIN_BITS - 6;                  // window 2^LB at fwin = 3
    wire [5:0] need = (fwin == 2'd0) ? 6'h3F : (fwin == 2'd1) ? 6'h0F :
                      (fwin == 2'd2) ? 6'h03 : 6'h00;
    wire last = (&win[LB-1:0]) & (&(win[LB+5:LB] | ~need));

    localparam [CW-1:0] CMAX = {CW{1'b1}};

    // I2C START/STOP timebase: a pulse every 4 system clocks, independent of
    // FWIN so that a wrong or default FWIN can never lock out I2C
    assign htick = &win[1:0];


    wire lo = sel ? (c < FMIN2) : (c < FMIN1);
    wire hi = sel ? (c > FMAX2) : (c > FMAX1);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            sel   <= 1'b0;
            s_d   <= 1'b0;
            win   <= {WIN_BITS{1'b0}};
            c     <= {CW{1'b0}};
            bad   <= 1'b0;
            done1 <= 1'b0;
            done2 <= 1'b0;
        end else begin
            s_d   <= s;
            win   <= win + 1'b1;               // free running; 'last' looks at the low bits
            bad   <= 1'b0;
            done1 <= 1'b0;
            done2 <= 1'b0;
            if (last) begin
                bad   <= lo | hi;
                done1 <= ~sel;
                done2 <= sel;
                sel   <= ~sel;
                c     <= {CW{1'b0}};
                // the first edge of the next window may be lost when switching
                // oscillators: a 1-count bias, irrelevant against the bounds
                s_d   <= sel ? s1 : s2;
            end else if (edg && c != CMAX) begin
                c <= c + 1'b1;                   // saturating
            end
        end
endmodule

`default_nettype wire
