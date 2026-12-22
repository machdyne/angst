// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_pwm: two channels, common period of 1024 steps of DIV+1 clocks
// (datasheet "PWM"). Duty 0 is always low, 1024 always high; new duty
// values take effect at the start of the next period.

`timescale 1ns/1ps
`default_nettype none

module einfall_pwm (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req,
    input  wire        we,
    input  wire [5:0]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,
    output reg  [1:0]  pwm
);
    reg [15:0] div, pre;
    reg [9:0]  step;
    reg [10:0] dc, dd, ac, ad;          // written / active duty

    function [10:0] clamp; input [31:0] v; clamp = v > 32'd1024 ? 11'd1024 : v[10:0]; endfunction


    // read data: from the current state, taken by the bus with ack
    always @(*) begin
        rdata = 32'd0;
        case (adr)
        6'h00: rdata = {16'd0, div};
        6'h01: rdata = {21'd0, dc};
        6'h02: rdata = {21'd0, dd};
        default: ;
        endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            div <= 16'd22; pre <= 16'd0; step <= 10'd0;
            dc <= 11'd0; dd <= 11'd0; ac <= 11'd0; ad <= 11'd0;
            pwm <= 2'b00; ack <= 1'b0;
        end else begin
            ack <= 1'b0;
            if (pre >= div) begin
                pre <= 16'd0;
                step <= step + 1'b1;
                if (step == 10'd1023) begin ac <= dc; ad <= dd; end
            end else pre <= pre + 1'b1;
            pwm <= {{1'b0, step} < ad, {1'b0, step} < ac};
            if (req && !ack) begin
                ack <= 1'b1;
                
                case (adr)
                6'h00: begin if (we) div <= wdata[15:0]; end
                6'h01: begin  if (we) dc  <= clamp(wdata); end
                6'h02: begin  if (we) dd  <= clamp(wdata); end
                default: ;
                endcase
            end
        end
endmodule

`default_nettype wire
