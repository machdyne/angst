// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_i2c_slave: byte-level I2C slave with clock stretching.
//
// The register layer sees, for a transaction to our 7-bit address:
//   ev_addr   address matched (rw = direction)
//   wr_req    a written byte (wr_byte, wr_first = first byte after the
//             address); SCL is held low after its ACK until wr_done
//   rd_req    a byte is needed; SCL is held low until rd_done (rd_byte)
//   ev_stop   STOP after an addressed transaction (also a repeated START)
// Every written byte is ACKed. The general-call address is ignored.
// SDA and SCL are only ever driven low.

`timescale 1ns/1ps
`default_nettype none

module einfall_i2c_slave (
    input  wire       clk,
    input  wire       rst_n,
    input  wire [6:0] addr,

    input  wire       scl_i,
    input  wire       sda_i,
    output reg        scl_oe,           // 1 = hold SCL low
    output reg        sda_oe,           // 1 = drive SDA low

    output reg        ev_addr,
    output reg        rw,
    output reg        wr_req,
    output reg  [7:0] wr_byte,
    output reg        wr_first,
    input  wire       wr_done,
    output reg        rd_req,
    input  wire       rd_done,
    input  wire [7:0] rd_byte,
    output reg        ev_stop,
    output reg        active            // addressed transaction in progress
);
    // ---------------- synchronizers ----------------
    reg [2:0] scl_s, sda_s;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin scl_s <= 3'b111; sda_s <= 3'b111; end
        else begin scl_s <= {scl_s[1:0], scl_i}; sda_s <= {sda_s[1:0], sda_i}; end

    wire scl = scl_s[1], scl_p = scl_s[2];
    wire sda = sda_s[1], sda_p = sda_s[2];
    wire scl_rise = scl && !scl_p;
    wire scl_fall = !scl && scl_p;
    wire start = scl && scl_p && sda_p && !sda;
    wire stop  = scl && scl_p && !sda_p && sda;

    localparam [2:0] T_IDLE = 3'd0, T_RX = 3'd1, T_ACK = 3'd2, T_TX = 3'd3,
                     T_MACK = 3'd4, T_WAIT = 3'd5;

    reg [2:0] st;
    reg [3:0] n;                        // bits done
    reg [7:0] sr;
    reg       is_addr;                  // receiving the address byte
    reg       first;
    reg       stretch_wr, stretch_rd;
    reg       nack;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= T_IDLE; n <= 4'd0; sr <= 8'd0; is_addr <= 1'b0; first <= 1'b0;
            stretch_wr <= 1'b0; stretch_rd <= 1'b0; nack <= 1'b0;
            scl_oe <= 1'b0; sda_oe <= 1'b0; ev_addr <= 1'b0; rw <= 1'b0;
            wr_req <= 1'b0; wr_byte <= 8'd0; wr_first <= 1'b0; rd_req <= 1'b0;
            ev_stop <= 1'b0; active <= 1'b0;
        end else begin
            ev_addr <= 1'b0;
            ev_stop <= 1'b0;

            // the register layer answers a stretched byte
            if (stretch_wr && wr_done) begin
                wr_req <= 1'b0;
                stretch_wr <= 1'b0;
                scl_oe <= 1'b0;
            end
            if (stretch_rd && rd_done) begin
                rd_req <= 1'b0;
                stretch_rd <= 1'b0;
                sr <= {rd_byte[6:0], 1'b0};
                sda_oe <= !rd_byte[7];
                scl_oe <= 1'b0;
                n <= 4'd1;
            end

            if (start || stop) begin
                if (active) ev_stop <= 1'b1;
                active <= 1'b0;
                sda_oe <= 1'b0;
                scl_oe <= 1'b0;
                wr_req <= 1'b0; rd_req <= 1'b0;
                stretch_wr <= 1'b0; stretch_rd <= 1'b0;
                st <= start ? T_RX : T_IDLE;
                n <= 4'd0;
                is_addr <= 1'b1;
            end else case (st)
            T_IDLE: ;
            T_RX:                                   // 8 bits in
                if (scl_rise) begin
                    sr <= {sr[6:0], sda};
                    n  <= n + 1'b1;
                end else if (scl_fall && n == 4'd8) begin
                    if (is_addr) begin
                        if (sr[7:1] == addr && sr[7:1] != 7'd0) begin
                            sda_oe  <= 1'b1;        // ACK
                            ev_addr <= 1'b1;
                            rw      <= sr[0];
                            active  <= 1'b1;
                            first   <= 1'b1;
                            st <= T_ACK;
                        end else
                            st <= T_IDLE;           // not for us
                    end else begin
                        sda_oe <= 1'b1;             // ACK every byte
                        wr_byte  <= sr;
                        wr_first <= first;
                        first <= 1'b0;
                        st <= T_ACK;
                    end
                end
            T_ACK:                                  // our ACK bit
                if (scl_fall) begin
                    sda_oe <= 1'b0;
                    n <= 4'd0;
                    if (is_addr && rw) begin        // read: fetch the first byte
                        is_addr <= 1'b0;
                        rd_req <= 1'b1;
                        stretch_rd <= 1'b1;
                        scl_oe <= 1'b1;
                        st <= T_TX;
                    end else if (is_addr) begin
                        is_addr <= 1'b0;
                        st <= T_RX;
                    end else begin                  // hand the byte over
                        wr_req <= 1'b1;
                        stretch_wr <= 1'b1;
                        scl_oe <= 1'b1;
                        st <= T_RX;
                    end
                end
            T_TX:                                   // 8 bits out
                if (!stretch_rd && scl_fall) begin
                    if (n == 4'd8) begin
                        sda_oe <= 1'b0;             // master ACKs
                        st <= T_MACK;
                    end else begin
                        sda_oe <= !sr[7];
                        sr <= {sr[6:0], 1'b0};
                        n <= n + 1'b1;
                    end
                end
            T_MACK:
                if (scl_rise)
                    nack <= sda;
                else if (scl_fall) begin
                    if (nack)
                        st <= T_WAIT;               // done until STOP/START
                    else begin
                        rd_req <= 1'b1;
                        stretch_rd <= 1'b1;
                        scl_oe <= 1'b1;
                        n <= 4'd0;
                        st <= T_TX;
                    end
                end
            default: ;                              // T_WAIT
            endcase
        end
endmodule

`default_nettype wire
