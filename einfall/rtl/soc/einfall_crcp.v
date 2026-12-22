// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_crcp: CRC peripheral registers (datasheet "CRC engine"). Drives
// the shared einfall_crc engine while the boot check is not using it.
// DATA32 queues four bytes, least significant first; a further access
// waits until the queue is empty and the engine idle, so VALUE always
// includes every byte written before it.

`timescale 1ns/1ps
`default_nettype none

module einfall_crcp (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req,
    input  wire        we,
    input  wire [5:0]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,
    // engine
    output reg         e_init,
    output reg         e_mode,
    output wire        e_valid,
    output wire [7:0]  e_byte,
    input  wire        e_busy,
    input  wire [31:0] e_value
);
    reg [31:0] q;                       // queued bytes
    reg [2:0]  qn;                      // bytes queued
    reg        fed;                     // a byte was handed over last clock

    assign e_valid = qn != 3'd0 && !e_busy && !fed;
    assign e_byte  = q[7:0];

    wire idle = qn == 3'd0 && !e_busy && !fed;

    // read data: from the current state, taken by the bus with ack
    always @(*) begin
        case (adr)
            6'h00:   rdata = {31'd0, e_mode};
            6'h03:   rdata = e_value;
            default: rdata = 32'd0;
            endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            ack <= 1'b0; e_init <= 1'b0; e_mode <= 1'b0;
            q <= 32'd0; qn <= 3'd0; fed <= 1'b0;
        end else begin
            ack    <= 1'b0;
            e_init <= 1'b0;
            fed    <= e_valid;
            if (e_valid) begin q <= {8'd0, q[31:8]}; qn <= qn - 1'b1; end
            if (req && !ack && idle) begin
                ack <= 1'b1;
                case (adr)
                6'h00: if (we) begin e_mode <= wdata[0]; e_init <= 1'b1; end
                6'h01: if (we) begin q <= {24'd0, wdata[7:0]}; qn <= 3'd1; end
                6'h02: if (we) begin q <= wdata; qn <= 3'd4; end
                default: ;
                endcase
            end
        end
endmodule

`default_nettype wire
