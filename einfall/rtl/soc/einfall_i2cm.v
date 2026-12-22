// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_i2cm: byte-level I2C master on C (SCL) and D (SDA), open drain
// (datasheet "I2C master"). A CMD write runs, in this order: START (or
// repeated START), WRITE DATA, READ into DATA, STOP. Waits while a slave
// stretches the clock; stops with STAT.ARB when another master wins.
//
// Each bit: SCL low for one half period, SDA changes in its middle (hold
// and setup of a quarter period each); SCL released, the high half period
// counted from when SCL is actually high; SDA sampled at its end.

`timescale 1ns/1ps
`default_nettype none

module einfall_i2cm (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req,
    input  wire        we,
    input  wire [5:0]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,
    output wire        irq,
    input  wire        scl_i,           // synchronized
    input  wire        sda_i,
    output reg         scl_oe,          // 1 = pull low
    output reg         sda_oe
);
    reg [15:0] div, tm;
    reg [7:0]  data;
    reg        busy, done, nack, arb, bus;
    reg [4:0]  ops;                     // pending: 0 START 1 WRITE 2 READ 3 STOP; 4 ACK
    reg [2:0]  ph;                      // phase within the current step
    reg [3:0]  bitn;                    // 0..7 data bits, 8 = acknowledge
    reg [1:0]  op;                      // current operation
    reg        scl_d, sda_d;

    assign irq = done;

    localparam O_START = 2'd0, O_WRITE = 2'd1, O_READ = 2'd2, O_STOP = 2'd3;

    wire [15:0] q1 = {1'b0, div[15:1]};         // quarter
    wire [15:0] q2 = div - q1;                  // remaining quarter
    wire        tz = tm == 16'd0;

    // bit to put on SDA in the current WRITE/READ bit
    wire wbit = bitn[3] ? 1'b1 : data[3'd7 - bitn[2:0]];          // WRITE: release for ACK
    wire rbit = bitn[3] ? !ops[4] : 1'b1;                          // READ: ACK = pull low


    // read data: from the current state, taken by the bus with ack
    always @(*) begin
        rdata = 32'd0;
        case (adr)
        6'h00: rdata = {16'd0, div};
        6'h02: rdata = {24'd0, data};
        6'h03: rdata = {27'd0, bus, arb, nack, done, busy};
        default: ;
        endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            div <= 16'd119; tm <= 16'd0; data <= 8'd0;
            busy <= 1'b0; done <= 1'b0; nack <= 1'b0; arb <= 1'b0; bus <= 1'b0;
            ops <= 5'd0; ph <= 3'd0; bitn <= 4'd0; op <= 2'd0;
            scl_oe <= 1'b0; sda_oe <= 1'b0; scl_d <= 1'b1; sda_d <= 1'b1;
            ack <= 1'b0;
        end else begin
            ack <= 1'b0;
            scl_d <= scl_i; sda_d <= sda_i;
            // bus busy: START .. STOP seen on the lines
            if (scl_i && scl_d && sda_d && !sda_i) bus <= 1'b1;
            if (scl_i && scl_d && !sda_d && sda_i) bus <= 1'b0;

            if (!tz) tm <= tm - 1'b1;

            if (busy && tz && ph == 3'd7) begin   // step finished: next one
                ph <= 3'd0; bitn <= 4'd0;
                if      (ops[0]) begin op <= O_START; ops[0] <= 1'b0; end
                else if (ops[1]) begin op <= O_WRITE; ops[1] <= 1'b0; end
                else if (ops[2]) begin op <= O_READ;  ops[2] <= 1'b0; end
                else if (ops[3]) begin op <= O_STOP;  ops[3] <= 1'b0; end
                else begin busy <= 1'b0; done <= 1'b1; end
            end else if (busy && tz) begin
                case (op)
                O_START:
                    case (ph)
                    3'd0: begin sda_oe <= 1'b0; tm <= q1; ph <= 3'd1; end
                    3'd1: begin scl_oe <= 1'b0; ph <= 3'd2; end
                    3'd2: if (scl_i) begin tm <= div; ph <= 3'd3; end      // stretching
                    3'd3: begin sda_oe <= 1'b1; tm <= div; ph <= 3'd4; end      // START
                    3'd4: begin scl_oe <= 1'b1; tm <= q1; ph <= 3'd7; end
                    default: ph <= 3'd7;
                    endcase
                O_STOP:
                    case (ph)
                    3'd0: begin sda_oe <= 1'b1; tm <= q2; ph <= 3'd1; end
                    3'd1: begin scl_oe <= 1'b0; ph <= 3'd2; end
                    3'd2: if (scl_i) begin tm <= div; ph <= 3'd3; end
                    3'd3: begin sda_oe <= 1'b0; tm <= div; ph <= 3'd7; end
                    default: ph <= 3'd7;
                    endcase
                default:                            // WRITE / READ, 9 bits
                    case (ph)
                    3'd0: begin                     // SCL low, middle: set SDA
                        sda_oe <= !(op == O_WRITE ? wbit : rbit);
                        tm <= q2; ph <= 3'd1;
                    end
                    3'd1: begin scl_oe <= 1'b0; ph <= 3'd2; end
                    3'd2: if (scl_i) begin tm <= div; ph <= 3'd3; end
                    3'd3: begin                     // end of SCL high: sample
                        if (op == O_WRITE && !bitn[3] && wbit && !sda_i) begin
                            arb <= 1'b1;            // lost: release the bus
                            scl_oe <= 1'b0; sda_oe <= 1'b0;
                            busy <= 1'b0; done <= 1'b1; ops <= 5'd0;
                        end else begin
                            if (bitn[3]) begin
                                if (op == O_WRITE) nack <= sda_i;
                            end else if (op == O_READ) data <= {data[6:0], sda_i};
                            scl_oe <= 1'b1; tm <= q1;
                            if (bitn[3]) ph <= 3'd7;
                            else begin bitn <= bitn + 1'b1; ph <= 3'd0; end
                        end
                    end
                    default: ph <= 3'd7;
                    endcase
                endcase
            end

            if (req && !ack) begin
                ack <= 1'b1;
                
                case (adr)
                6'h00: begin if (we && !busy) div <= wdata[15:0]; end
                6'h01: if (we && !busy && |wdata[3:0]) begin
                    ops <= wdata[4:0]; busy <= 1'b1; done <= 1'b0; nack <= 1'b0;
                    ph <= 3'd7; tm <= 16'd0;    // start with the first operation
                end
                6'h02: begin if (we && !busy) data <= wdata[7:0]; end
                6'h03: begin
                    
                    if (we) begin
                        if (wdata[1]) done <= 1'b0;
                        if (wdata[3]) arb <= 1'b0;
                    end
                end
                default: ;
                endcase
            end
        end
endmodule

`default_nettype wire
