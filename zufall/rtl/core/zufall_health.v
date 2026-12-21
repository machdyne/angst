// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_health: continuous health tests on the raw bit stream.
//
// 1. Repetition count test, SP 800-90B 4.4.1 (continuous).
//    Fails when RCT_CUTOFF identical consecutive samples occur.
//
// 2. Rotating periodicity test (Zufall-specific).
//    Same run-length test at lag k: counts consecutive samples with
//    x[i] == x[i-k]. One counter is time-shared: it tests lag k for
//    2^ROT_LOG2 samples, then moves on to the next lag in 2 .. LAG_MAX.
//    A pair of locked oscillators produces a persistent periodic pattern
//    (0101..., 001001..., ...) that both the RCT and the APT miss; any period
//    p <= LAG_MAX is detected within one rotation of the counter.
//    2^ROT_LOG2 must exceed RCT_CUTOFF so that each lag gets a fair chance.
//
// 3. Adaptive proportion test, SP 800-90B 4.4.2 (binary, window 2^APT_LOG2W).
//    Fails when the first sample of a window occurs >= APT_CUTOFF times.
//
// Cutoffs depend on the claimed entropy H and false-alarm rate alpha; see
// tools/cutoffs.py. Defaults: H = 0.5, alpha = 2^-40. The periodicity test
// uses the RCT cutoff: for any IID source P(x[i] == x[i-k]) is no larger
// than P(x[i] == x[i-1]).
//
// A clear in the core resets this module (through rst_n), so that no test
// can fire on samples taken before the clear.
//
// Fail outputs are single-cycle pulses; the core makes them sticky.
// hit is the same condition one cycle earlier (combinational, on the sample
// at bit_i), so the core can withhold the failing sample itself.

`timescale 1ns/1ps
`default_nettype none

module zufall_health #(
    parameter RCT_CUTOFF = 81,
    parameter LAG_MAX    = 9,       // periodicity lags 2 .. LAG_MAX (<= 15)
    parameter ROT_LOG2   = 8,       // samples per lag = 2^ROT_LOG2
    parameter APT_LOG2W  = 10,
    parameter APT_CUTOFF = 824
) (
    input  wire clk,
    input  wire rst_n,
    input  wire bit_i,
    input  wire valid_i,
    output reg  fail_rct,       // repetition count failure
    output reg  fail_per,       // periodicity failure
    output reg  fail_apt,       // adaptive proportion failure
    output reg  window_done,    // an APT window completed (startup tracking)
    output wire hit             // a test fails on the current sample
);
    localparam RW = $clog2(RCT_CUTOFF);        // run counter width
    localparam AW = APT_LOG2W;
    localparam CW = $clog2(APT_CUTOFF + 1);    // APT count width
    localparam [RW-1:0] RUN_LAST = RCT_CUTOFF - 2;
    localparam [3:0]    LAG_TOP  = LAG_MAX;

    // APT state (declared first: the periodicity test reuses apt_idx)
    reg [AW-1:0] apt_idx;        // position within window
    reg [CW-1:0] apt_cnt;        // occurrences of reference sample
    reg          apt_ref;
    reg          apt_failed;     // report at most once per window

    // ---------------- sample history ----------------
    // Reset to zero. Before LAG_MAX samples have arrived the zero history can
    // contribute at most LAG_MAX spurious matches, far below any cutoff.
    reg [LAG_MAX:1] hist;        // hist[k] = x[i-k]

    always @(posedge clk or negedge rst_n)
        if (!rst_n)       hist <= {LAG_MAX{1'b0}};
        else if (valid_i) hist <= {hist[LAG_MAX-1:1], bit_i};

    // ---------------- repetition count (lag 1) ----------------
    reg  [RW-1:0] rct_run;       // consecutive matches at lag 1
    wire rct_match = (bit_i == hist[1]);
    wire rct_hit   = valid_i && rct_match && (rct_run == RUN_LAST);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            rct_run  <= {RW{1'b0}};
            fail_rct <= 1'b0;
        end else begin
            fail_rct <= rct_hit;
            if (valid_i)
                rct_run <= (rct_match && !rct_hit) ? rct_run + 1'b1 : {RW{1'b0}};
        end

    // ---------------- rotating periodicity test ----------------
    // The lag advances every 2^ROT_LOG2 samples, timed by the low bits of
    // the APT window index (ROT_LOG2 <= APT_LOG2W).
    reg  [3:0]    lag;           // current lag, 2 .. LAG_MAX
    reg  [RW-1:0] per_run;
    wire per_match = (bit_i == hist[lag]);
    wire per_hit   = valid_i && per_match && (per_run == RUN_LAST);
    wire rot_last  = &apt_idx[ROT_LOG2-1:0];

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            lag      <= 4'd2;
            per_run  <= {RW{1'b0}};
            fail_per <= 1'b0;
        end else begin
            fail_per <= per_hit;
            if (valid_i) begin
                if (rot_last) begin
                    lag     <= (lag == LAG_TOP) ? 4'd2 : lag + 1'b1;
                    per_run <= {RW{1'b0}};
                end else begin
                    per_run <= (per_match && !per_hit) ? per_run + 1'b1 : {RW{1'b0}};
                end
            end
        end

    // ---------------- adaptive proportion ----------------
    wire apt_hit = valid_i && (apt_idx != {AW{1'b0}}) && (bit_i == apt_ref) &&
                   !apt_failed && (apt_cnt == APT_CUTOFF - 1);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            apt_idx     <= {AW{1'b0}};
            apt_cnt     <= {CW{1'b0}};
            apt_ref     <= 1'b0;
            apt_failed  <= 1'b0;
            fail_apt    <= 1'b0;
            window_done <= 1'b0;
        end else begin
            fail_apt    <= 1'b0;
            window_done <= 1'b0;
            if (valid_i) begin
                apt_idx <= apt_idx + 1'b1;
                if (apt_idx == {AW{1'b0}}) begin
                    apt_ref    <= bit_i;
                    apt_cnt    <= {{(CW-1){1'b0}}, 1'b1};
                    apt_failed <= 1'b0;
                end else if (bit_i == apt_ref && !apt_failed) begin
                    if (apt_cnt == APT_CUTOFF - 1) begin
                        fail_apt   <= 1'b1;
                        apt_failed <= 1'b1;
                    end else begin
                        apt_cnt <= apt_cnt + 1'b1;
                    end
                end
                window_done <= &apt_idx;
            end
        end

    assign hit = rct_hit | per_hit | apt_hit;
endmodule

`default_nettype wire
