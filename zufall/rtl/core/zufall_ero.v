// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_ero: elementary ring-oscillator TRNG sampler (RO2 clock domain).
//
// RO1 is sampled on every RO2 edge by a two-flop resolver; once every
// 2^k RO2 periods the resolved value is captured as one raw bit. Jitter
// accumulated over those 2^k periods is the entropy source (Baudet et al.,
// "On the security of oscillator-based random number generators",
// Journal of Cryptology 24(2):398-425, 2011).
//
// k = DIV_BITS normally. With low_sel = 1 (CONFIG.LOW, jitter-measurement
// mode) k = LOW_BITS: RO1 is sampled every 2^LOW_BITS RO2 periods, so short
// that successive samples are strongly dependent for any realistic jitter.
// The host measures the jitter from the decay of their correlation with
// lag (Zufall datasheet, entropy assessment). Longer accumulation
// (CONFIG.DIV) is done in the system clock domain by discarding samples,
// which is equivalent for the eRO model: each bit depends only on the phase
// of RO1 at its sampling instant.
//
// Hand-off to the system clock: 'bit_o' is updated together with a toggle of
// 'tgl_o' and then held for at least 2^LOW_BITS RO2 periods, which must
// comfortably exceed the synchronizer latency in the system clock domain
// (hence the minimum system clock in LOW mode).
//
// The counter also provides RO2's prescaled output for the frequency monitor
// (pre_o) and the timebase of the clock-loss detector (tb_o).

`timescale 1ns/1ps
`default_nettype none

module zufall_ero #(
    parameter DIV_BITS = 12,         // accumulation 2^DIV_BITS RO2 periods
    parameter LOW_BITS = 6,          // LOW mode: 2^LOW_BITS RO2 periods
    parameter PRE_BIT  = 6,          // cnt[PRE_BIT] = f_ro2 / 2^(PRE_BIT+1)
    parameter TB_BIT   = 9           // cnt[TB_BIT]  = f_ro2 / 2^(TB_BIT+1)
) (
    input  wire       ro2,        // sampling clock
    input  wire       rst_n,      // synchronized to ro2
    input  wire       ro1,        // sampled oscillator (asynchronous)
    input  wire       low_sel,    // CONFIG.LOW: asynchronous, quasi-static
    output reg        bit_o,
    output reg        tgl_o,
    output wire       pre_o,      // prescaled RO2 for the frequency monitor
    output wire       tb_o        // RO2 timebase for the clock-loss detector
);
    localparam CW = (DIV_BITS > TB_BIT) ? DIV_BITS : TB_BIT + 1;

    // two-flop resolver: the first flop is where the entropy is captured
    (* keep *) reg r1;
    reg            r2;

    reg [CW-1:0] cnt;
    wire         sel;

    zufall_sync #(.W(1)) u_sync_sel (.clk(ro2), .rst_n(rst_n), .d(low_sel), .q(sel));

    // tick when the selected number of low counter bits are all ones
    wire tick = sel ? &cnt[LOW_BITS-1:0] : &cnt[DIV_BITS-1:0];

    assign pre_o = cnt[PRE_BIT];
    assign tb_o  = cnt[TB_BIT];

    always @(posedge ro2 or negedge rst_n)
        if (!rst_n) begin
            r1    <= 1'b0;
            r2    <= 1'b0;
            cnt   <= {CW{1'b0}};
            bit_o <= 1'b0;
            tgl_o <= 1'b0;
        end else begin
            r1  <= ro1;
            r2  <= r1;
            cnt <= cnt + 1'b1;
            if (tick) begin
                bit_o <= r2;
                tgl_o <= ~tgl_o;
            end
        end
endmodule

`default_nettype wire
