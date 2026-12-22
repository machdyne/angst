// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_gpio: C/D pin functions, pulls, edge interrupts (datasheet "GPIO
// and pin functions"). Index 0 = C, 1 = D. C and D are high impedance until
// firmware sets a function.

`timescale 1ns/1ps
`default_nettype none

module einfall_gpio (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req,
    input  wire        we,
    input  wire [5:0]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,
    output wire        irq,
    // pads
    input  wire [1:0]  pin_i,
    output reg  [1:0]  pin_oe,
    output reg  [1:0]  pin_o,
    output wire [1:0]  pin_pu,
    output wire [1:0]  pin_pd,
    output wire [1:0]  pin_s,           // synchronized pin levels
    // functions
    output wire        uart_rx_en,      // C is the UART RX
    input  wire        uart_tx,
    input  wire        i2cm_scl_oe,     // 1 = pull low
    input  wire        i2cm_sda_oe,
    input  wire [1:0]  pwm
);
    reg [2:0] fc, fd;
    reg [3:0] pull, iedge;
    reg [1:0] out, iflag;
    reg [1:0] s1, s2, s3;

    assign pin_s  = s2;
    assign pin_pu = {pull[3:2] == 2'd1, pull[1:0] == 2'd1};
    assign pin_pd = {pull[3:2] == 2'd2, pull[1:0] == 2'd2};
    assign uart_rx_en = fc == 3'd4;
    assign irq = |iflag;

    // pin drivers
    function [1:0] drive;               // {oe, o}
        input [2:0] f;
        input       o, uart, i2c_oe, p;
        case (f)
        3'd2:    drive = {1'b1, o};
        3'd3:    drive = {!o, 1'b0};
        3'd4:    drive = {uart, 1'b1};          // C: RX (uart = 0), D: TX
        3'd5:    drive = {i2c_oe, 1'b0};
        3'd6:    drive = {1'b1, p};
        default: drive = 2'b00;
        endcase
    endfunction

    wire [1:0] dc = drive(fc, out[0], 1'b0, i2cm_scl_oe, pwm[0]);
    wire [1:0] dd = drive(fd, out[1], 1'b1, i2cm_sda_oe, pwm[1]);


    // read data: from the current state, taken by the bus with ack
    always @(*) begin
        rdata = 32'd0;
        case (adr)
        6'h00: rdata = {25'd0, fd, 1'b0, fc};
        6'h01: rdata = {28'd0, pull};
        6'h02: rdata = {30'd0, out};
        6'h03: rdata = {30'd0, s2};
        6'h04: rdata = {28'd0, iedge};
        6'h05: rdata = {30'd0, iflag};
        default: ;
        endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            pin_oe <= 2'b00; pin_o <= 2'b00;
        end else begin
            pin_oe <= {dd[1], dc[1]};
            pin_o  <= {(fd == 3'd4) ? uart_tx : dd[0], dc[0]};
        end

    wire [1:0] rise = s2 & ~s3;
    wire [1:0] fall = ~s2 & s3;
    wire [1:0] hit  = (rise & {iedge[2], iedge[0]}) | (fall & {iedge[3], iedge[1]});

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            fc <= 3'd0; fd <= 3'd0; pull <= 4'd0; iedge <= 4'd0; out <= 2'd0;
            iflag <= 2'd0; s1 <= 2'b11; s2 <= 2'b11; s3 <= 2'b11;
            ack <= 1'b0;
        end else begin
            s1 <= pin_i; s2 <= s1; s3 <= s2;
            ack <= 1'b0;
            iflag <= iflag | hit;
            if (req && !ack) begin
                ack <= 1'b1;
                
                case (adr)
                6'h00: begin
                    
                    if (we) begin
                        fc <= wdata[2:0] > 3'd6 ? 3'd0 : wdata[2:0];
                        fd <= wdata[6:4] > 3'd6 ? 3'd0 : wdata[6:4];
                    end
                end
                6'h01: begin  if (we) pull  <= wdata[3:0]; end
                6'h02: begin   if (we) out   <= wdata[1:0]; end
                6'h04: begin if (we) iedge <= wdata[3:0]; end
                6'h05: begin
                    
                    if (we) iflag <= (iflag & ~wdata[1:0]) | hit;
                end
                default: ;
                endcase
            end
        end
endmodule

`default_nettype wire
