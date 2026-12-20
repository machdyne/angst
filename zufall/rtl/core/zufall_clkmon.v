// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_clkmon: system-clock loss detector (RO2 clock domain).
//
// The system clock toggles 'alive' every cycle. 'tb' is a timebase in the
// RO2 domain (a bit of the eRO divider counter, TB_BIT in the core, which
// rises every 2^(TB_BIT+1) RO2 periods). If no change of 'alive' is seen between two rising edges of
// 'tb', 'lost' is set. 'lost' stays set until a change of 'clr' (a toggle
// from the system clock domain, sent on CLEAR) or reset. The core ORs 'lost'
// directly into the FAULT pin, so FAULT is forced high even while the system
// clock is stopped and every other register is frozen.
//
// With 2^10 RO2 periods (~15 us at ~70 MHz) any system clock above a few
// hundred kHz keeps the detector quiet, also with much faster (ASIC)
// oscillators; detection takes at most two timebase periods.

`timescale 1ns/1ps
`default_nettype none

module zufall_clkmon (
    input  wire ro2,
    input  wire rst_n,          // synchronized to ro2
    input  wire tb,             // RO2-domain timebase (prescaler bit)
    input  wire alive,          // toggles every system clock (asynchronous)
    input  wire clr,            // toggles on CLEAR (asynchronous)
    output reg  lost
);
    wire a_s, c_s;
    reg  a_d, c_d, tb_d, seen;

    zufall_sync #(.W(2)) u_sync (.clk(ro2), .rst_n(rst_n), .d({clr, alive}), .q({c_s, a_s}));

    wire tick = tb & ~tb_d;

    always @(posedge ro2 or negedge rst_n)
        if (!rst_n) begin
            a_d  <= 1'b0;
            c_d  <= 1'b0;
            tb_d <= 1'b0;
            seen <= 1'b1;
            lost <= 1'b0;
        end else begin
            a_d  <= a_s;
            c_d  <= c_s;
            tb_d <= tb;
            if (tick) begin
                if (!seen) lost <= 1'b1;
                seen <= a_s ^ a_d;
            end else if (a_s ^ a_d) begin
                seen <= 1'b1;
            end
            if (c_s ^ c_d) lost <= 1'b0;
        end
endmodule

`default_nettype wire
