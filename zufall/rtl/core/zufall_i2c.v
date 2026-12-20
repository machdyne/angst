// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_i2c: compact I2C target (slave), 7-bit address, register access.
//
// Oversampled in the system clock domain (no logic is clocked by SCL).
// Standard (100 kHz) and fast mode (400 kHz) with f_sys >= 20 MHz.
// No clock stretching, no general call.
//
// Protocol (register pointer, auto-incrementing):
//   write:  S  ADDR+W  ACK  PTR  ACK  DATA0  ACK  DATA1  ACK ...  P
//           DATAn is written to register PTR+n
//   read:   S  ADDR+W  ACK  PTR  ACK  Sr  ADDR+R  ACK  DATA0  mACK  DATA1 ... mNACK  P
//           DATAn is read from register PTR+n
//
// Register interface:
//   * 'wr' pulses for one cycle; 'waddr' (the pointer) and 'wdata' (the
//     shift register) are valid during that cycle
//   * read bits are taken from 'rdata' (combinational, register 'raddr') one
//     at a time as they are shifted out, so a register that changes during
//     the byte can be read with a mix of old and new bits
//
// Structure follows the Zwölf I2C slave (Lone Dynamics), reduced for size:
// hard-wired address, receive-only shift register, two-flop synchronizers.

`timescale 1ns/1ps
`default_nettype none

module zufall_i2c #(
    parameter [6:0] ADDR = 7'h15,
    parameter       AW   = 3,           // register address bits
    parameter       HOLD = 1            // 1: SDA hold for START/STOP (production)
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          scl,           // pad input (asynchronous)
    input  wire          sda,           // pad input (asynchronous)
    output reg           sda_oe,        // 1 = pull SDA low
    output reg           wr,
    output wire [AW-1:0] waddr,
    output wire [7:0]    wdata,
    output wire [AW-1:0] raddr,
    input  wire [7:0]    rdata,
    input  wire          htick          // START/STOP timebase (frequency monitor)
);
    wire scl_s, sda_s;
    reg  scl_d;
    zufall_sync #(.W(2), .RV(2'b11)) u_sync (
        .clk(clk), .rst_n(rst_n), .d({scl, sda}), .q({scl_s, sda_s})
    );

    wire scl_rise = scl_s & ~scl_d;
    wire scl_fall = ~scl_s & scl_d;
    // START/STOP detection with an SDA hold time (UM10204 requires a device
    // to bridge the undefined region of a slow SCL fall: a controller may
    // change SDA right after SCL falls, before this device's SCL input has
    // crossed its threshold). SDA and SCL are sampled on 'htick' (every 4
    // system clocks); an SDA change is a START or STOP only if SCL was high
    // on the ticks before and after it and is still high when it is
    // evaluated, 4..8 clocks after the change. A data change within 4 clocks
    // after SCL falls is therefore ignored, as is one made while SCL was low.
    // Requirement on the controller: START/STOP setup and hold >= 12 clocks.
    // HOLD = 0 (characterization build only, for space): plain detection.
    reg  sda_t1, sda_t2, scl_t1, scl_t2;
    wire tk      = (HOLD != 0) ? htick : 1'b1;
    wire hold_ok = htick & scl_s & scl_t1 & scl_t2;
    wire start   = (HOLD != 0) ? (hold_ok & ~sda_t1 &  sda_t2)
                               : (scl_s & scl_d & ~sda_s &  sda_t1);
    wire stop    = (HOLD != 0) ? (hold_ok &  sda_t1 & ~sda_t2)
                               : (scl_s & scl_d &  sda_s & ~sda_t1);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            sda_t1 <= 1'b1;
            sda_t2 <= 1'b1;
            scl_t1 <= 1'b1;
            scl_t2 <= 1'b1;
        end else if (tk) begin
            sda_t1 <= sda_s;
            sda_t2 <= sda_t1;
            scl_t1 <= scl_s;
            scl_t2 <= scl_t1;
        end

    reg           active;               // addressed, transaction in progress
    reg  [3:0]    bitn;                 // 0..7 data bits, 8 = acknowledge clock,
                                        // 15 = START seen, SCL not yet low
    reg  [1:0]    phase;                // 0 address, 1 pointer, 2 data
    reg           rd;                   // read transfer
    reg  [7:0]    sr;                   // receive shift register
    reg  [AW-1:0] ptr;
    reg           mack;                 // controller acknowledged last read byte

    assign raddr = ptr;
    assign waddr = ptr;
    assign wdata = sr;

    wire sending = rd & (phase == 2'd2);
    wire tx_next = rdata[3'd6 - bitn[2:0]];   // bit to present after this fall

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            scl_d  <= 1'b1;
            active <= 1'b0;
            bitn   <= 4'd0;
            phase  <= 2'd0;
            rd     <= 1'b0;
            sr     <= 8'd0;
            ptr    <= {AW{1'b0}};
            mack   <= 1'b0;
            sda_oe <= 1'b0;
            wr     <= 1'b0;
        end else begin
            scl_d <= scl_s;
            wr    <= 1'b0;

            if (start) begin                       // START or repeated START
                active <= 1'b1;
                bitn   <= 4'hF;
                phase  <= 2'd0;
                rd     <= 1'b0;
                sda_oe <= 1'b0;
            end else if (stop) begin
                active <= 1'b0;
                sda_oe <= 1'b0;
            end else if (active) begin
                if (scl_rise) begin
                    if (bitn[3]) mack <= ~sda_s;   // acknowledge clock
                    else         sr   <= {sr[6:0], sda_s};
                end

                if (scl_fall) begin
                    if (bitn == 4'hF) begin
                        bitn <= 4'd0;              // end of the START condition
                    end else if (bitn == 4'd7) begin
                        // eighth bit done: acknowledge clock follows
                        bitn   <= 4'd8;
                        sda_oe <= 1'b0;
                        if (phase == 2'd0) begin
                            if (sr[7:1] == ADDR) begin
                                sda_oe <= 1'b1;
                                rd     <= sr[0];
                            end else begin
                                active <= 1'b0;    // not for us
                            end
                        end else if (sending) begin
                            ptr <= ptr + 1'b1;     // byte sent
                        end else begin
                            sda_oe <= 1'b1;        // acknowledge write
                            if (phase == 2'd1) ptr <= sr[AW-1:0];
                            else               wr  <= 1'b1;
                        end
                    end else if (bitn[3]) begin
                        // acknowledge clock done
                        bitn   <= 4'd0;
                        sda_oe <= 1'b0;
                        if (rd) begin
                            if (phase == 2'd0 || mack) begin
                                phase  <= 2'd2;
                                sda_oe <= ~rdata[7];
                            end else begin
                                active <= 1'b0;    // controller NACK: done
                            end
                        end else if (phase == 2'd2) begin
                            ptr <= ptr + 1'b1;     // byte written
                        end else begin
                            phase <= phase + 1'b1;
                        end
                    end else begin
                        bitn <= bitn + 1'b1;
                        if (sending) sda_oe <= ~tx_next;
                    end
                end
            end
        end
endmodule

`default_nettype wire
