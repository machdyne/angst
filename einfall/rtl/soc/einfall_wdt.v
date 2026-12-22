// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_wdt: watchdog (datasheet "Watchdog"). Enabled from reset with a
// timeout of 2^26 clocks; pauses while the CPU is held; interrupt from half
// the timeout until the next kick; chip reset at the timeout.

`timescale 1ns/1ps
`default_nettype none

module einfall_wdt (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        restart,         // Sechs RUN: as after reset
    input  wire        pause,           // CPU held
    input  wire        req,
    input  wire        we,
    input  wire [5:0]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,
    output wire        irq,             // warning: half the timeout
    output reg         bite             // one-clock reset request
);
    reg        en, lock;
    reg [3:0]  n;
    reg [35:0] cnt;

    // the count reaches 2^(19+n) (warning) and 2^(20+n) (reset): one bit each
    wire [15:0] hb = cnt[34:19];
    assign irq = en && hb[n];
    wire  full = cnt[20 + n];


    // read data: from the current state, taken by the bus with ack
    always @(*) begin
        rdata = 32'd0;
        case (adr)
        6'h00: rdata = 32'd0;
        6'h01: rdata = {24'd0, lock, 2'b00, n, en};
        6'h02: rdata = {12'd0, cnt[35:16]};
        default: ;
        endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            en <= 1'b1; lock <= 1'b0; n <= 4'd6; cnt <= 36'd0;
            ack <= 1'b0; bite <= 1'b0;
        end else if (restart) begin
            en <= 1'b1; lock <= 1'b0; n <= 4'd6; cnt <= 36'd0;
            ack <= 1'b0; bite <= 1'b0;
        end else begin
            ack  <= 1'b0;
            bite <= 1'b0;
            if (en && !pause) begin
                if (full) begin bite <= 1'b1; cnt <= 36'd0; end
                else cnt <= cnt + 1'b1;
            end
            if (req && !ack) begin
                ack <= 1'b1;
                case (adr)
                6'h00: begin
                    
                    if (we && wdata == 32'h4B49_434B) cnt <= 36'd0;     // "KICK"
                end
                6'h01: begin
                    
                    if (we && !lock && wdata[31:16] == 16'h5744) begin
                        en <= wdata[0]; n <= wdata[4:1]; lock <= wdata[7];
                        cnt <= 36'd0;
                    end
                end
                default: ;
                endcase
            end
        end
endmodule

`default_nettype wire
