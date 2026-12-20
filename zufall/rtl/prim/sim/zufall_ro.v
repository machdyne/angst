// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_ro (simulation model): behavioural ring oscillator with Gaussian
// period jitter and fault-injection hooks. Never synthesized.
//
// Nominal half-period = STAGES * STAGE_PS. Each half-period gets independent
// Gaussian jitter of JITTER_PS (1 sigma). The testbench may set:
//   stall = 1   -> oscillator stops (stuck output)
//   lock  = 1   -> jitter removed and half-period forced to LOCK_PS, modelling
//                  injection locking to an external periodic disturbance

`timescale 1ns/1ps
`default_nettype none

module zufall_ro #(
    parameter STAGES    = 3,
    parameter STAGE_PS  = 1200,
    parameter JITTER_PS = 15,
    parameter SEED      = 1
) (
    input  wire en,
    output reg  osc
);
    integer seed;
    integer half_ps;
    reg     stall;
    reg     lock;
    integer lock_ps;

    initial begin
        seed    = SEED;
        osc     = 1'b0;
        stall   = 1'b0;
        lock    = 1'b0;
        lock_ps = STAGES * STAGE_PS;
    end

    always begin
        if (!en || stall) begin
            #1;                                   // 1 ns poll while stopped
        end else begin
            if (lock)
                half_ps = lock_ps;
            else begin
                half_ps = STAGES * STAGE_PS + $dist_normal(seed, 0, JITTER_PS);
                // clamp the Gaussian tail: a non-positive delay is meaningless
                if (half_ps < STAGES * STAGE_PS / 4) half_ps = STAGES * STAGE_PS / 4;
            end
            #(half_ps / 1000.0);
            osc = ~osc;
        end
    end
endmodule

`default_nettype wire
