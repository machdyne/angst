// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_zufall: Angst Zufall (zufall_engine) on the peripheral bus
// (datasheet "Angst Zufall"). Engine registers at word offsets 0x00-0x10;
// released bits collected LSB first into DATA. The engine is reset only by
// RESETN / power-on (arst_n), never by software or Sechs resets.

`timescale 1ns/1ps
`default_nettype none

module einfall_zufall #(
    parameter [3:0] ZREV      = 4'h0,
    parameter       DIV_BITS  = 12,     // eRO sampling (simulation: smaller)
    parameter       LOW_BITS  = 6
) (
    input  wire        clk,
    input  wire        arst_n,          // RESETN / power-on only
    input  wire        rst_n,           // collector: system reset
    input  wire        ro1,
    input  wire        ro2,
    input  wire        req,
    input  wire        we,
    input  wire [5:0]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,           // valid with ack
    output wire        irq
);
    wire       z_out, z_tgl, z_fault;
    wire [7:0] z_rdata;
    wire       z_wr = req && !ack && we && adr <= 6'h04;

    zufall_engine #(.REV(ZREV), .DIV_BITS(DIV_BITS), .LOW_BITS(LOW_BITS)) u_engine (
        .clk(clk), .arst_n(arst_n), .ro1(ro1), .ro2(ro2),
        .reg_wr(z_wr), .reg_waddr(adr[2:0]), .reg_wdata(wdata[7:0]),
        .reg_raddr(adr[2:0]), .reg_rdata(z_rdata),
        .htick(), .srst_n(),
        .out_bit(z_out), .out_tgl(z_tgl), .fault(z_fault), .p1(), .p2()
    );

    reg [31:0] word;
    reg [5:0]  n;
    reg        ovr, coll, raw, ie, tgl_d;

    assign irq = ie && n == 6'd32;

    // read data: from the current state, taken by the bus with ack; a DATA
    // read empties the word with ack, after the bus has taken it
    always @(*) begin
        rdata = 32'd0;
        case (adr)
        6'h00, 6'h01, 6'h02, 6'h03, 6'h04: rdata = {24'd0, z_rdata};
        6'h08: rdata = word;
        6'h09: rdata = {23'd0, ovr, z_fault, n == 6'd32, n};
        6'h0A: rdata = {29'd0, ie, raw, coll};
        default: ;
        endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    wire bit_in = coll && z_tgl != tgl_d && (!z_fault || raw);
    wire taken  = ack && !we && adr == 6'h08;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            word <= 32'd0; n <= 6'd0; ovr <= 1'b0; coll <= 1'b0; raw <= 1'b0;
            ie <= 1'b0; tgl_d <= 1'b0; ack <= 1'b0;
        end else begin
            ack   <= 1'b0;
            tgl_d <= z_tgl;
            if (taken) begin
                word <= {31'd0, bit_in & z_out};
                n    <= {5'd0, bit_in};
            end else if (bit_in) begin
                if (n == 6'd32) ovr <= 1'b1;
                else begin word[n[4:0]] <= z_out; n <= n + 1'b1; end
            end
            if (req && !ack) begin
                ack <= 1'b1;
                case (adr)
                6'h09: if (we && wdata[8]) ovr <= 1'b0;
                6'h0A: if (we) begin coll <= wdata[0]; raw <= wdata[1]; ie <= wdata[2]; end
                default: ;
                endcase
            end
        end
endmodule

`default_nettype wire
