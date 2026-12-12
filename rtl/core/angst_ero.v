// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// angst_ero: elementary ring-oscillator TRNG sampler (RO2 clock domain).
//
// RO1 is sampled on every RO2 edge by a two-flop resolver; once every
// 2^k RO2 periods the resolved value is captured as one raw bit. Jitter
// accumulated over those 2^k periods is the entropy source (Baudet et al.,
// "On the security of oscillator-based random number generators",
// Journal of Cryptology 24(2):398-425, 2011).
//
// k = DIV_BITS - low_sel: production uses low_sel = 0 (2^DIV_BITS periods).
// low_sel = 1..3 (characterization build only) shortens the accumulation to
// 2^(DIV_BITS-1) .. 2^(DIV_BITS-3) periods to measure entropy against
// accumulation time. Longer accumulation (CONFIG.DIV) is done in the system
// clock domain by discarding samples, which is equivalent for the eRO model:
// the phase of RO1 keeps accumulating jitter between the samples that are
// used.
//
// Hand-off to the system clock: 'bit_o' is updated together with a toggle of
// 'tgl_o' and then held for at least 2^(DIV_BITS-3) RO2 periods, which must
// comfortably exceed the synchronizer latency in the system clock domain.
//
// The counter also provides RO2's prescaled output for the frequency monitor
// (pre_o) and the timebase of the clock-loss detector (tb_o).

`timescale 1ns/1ps
`default_nettype none

module angst_ero #(
    parameter DIV_BITS = 12,         // production accumulation 2^DIV_BITS RO2 periods
    parameter PRE_BIT  = 6,          // cnt[PRE_BIT] = f_ro2 / 2^(PRE_BIT+1)
    parameter TB_BIT   = 9           // cnt[TB_BIT]  = f_ro2 / 2^(TB_BIT+1)
) (
    input  wire       ro2,        // sampling clock
    input  wire       rst_n,      // synchronized to ro2
    input  wire       ro1,        // sampled oscillator (asynchronous)
    input  wire [1:0] low_sel,    // asynchronous, quasi-static; 0 in production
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
    wire [1:0]   sel;

    angst_sync #(.W(2)) u_sync_sel (.clk(ro2), .rst_n(rst_n), .d(low_sel), .q(sel));

    // tick when the selected number of low counter bits are all ones
    wire t0 = &cnt[DIV_BITS-1:0];
    wire t1 = &cnt[DIV_BITS-2:0];
    wire t2 = &cnt[DIV_BITS-3:0];
    wire t3 = &cnt[DIV_BITS-4:0];
    wire tick = (sel == 2'd0) ? t0 :
                (sel == 2'd1) ? t1 :
                (sel == 2'd2) ? t2 : t3;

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
