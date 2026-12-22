// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_boot: start-up check of the SPI memory (no boot ROM).
//
// 1. Probe: read word 0 with 2-, 3- and 1-byte addresses until the magic
//    "LSAE" matches (a wrong width shifts the data).
// 2. Header: LENGTH (0x04), ENTRY (0x08), CRC (0x0C), configuration word
//    (0x10: ADDR, ~ADDR, TRIM, ~TRIM).
// 3. CRC-32 over the body (0x20 .. 0x20 + LENGTH - 1).
// Results are held until the next start (reset or the loader's CHECK).

`timescale 1ns/1ps
`default_nettype none

module einfall_boot (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,

    // SPI word reads
    output reg  [1:0]  awidth,
    output reg         inval,
    output reg         rd_req,
    output reg  [23:0] rd_adr,
    input  wire        rd_ack,
    input  wire [31:0] rd_data,

    // CRC engine
    output reg         crc_init,
    output reg         crc_valid,
    output reg  [7:0]  crc_byte,
    input  wire        crc_busy,
    input  wire [31:0] crc_value,

    output reg         busy,
    output reg         mem_found,
    output reg         addr_ok,
    output reg  [6:0]  cfg_addr,
    output reg         trim_ok,
    output reg  [5:0]  cfg_trim,
    output reg         img_valid,
    output reg         img_bad,         // header found, image wrong
    output reg  [31:0] entry,
    output reg  [23:0] protect          // end of image, 256-byte aligned
);
    localparam [31:0] MAGIC = 32'h4541_534C;    // bytes 4C 53 41 45 "LSAE"
    localparam [3:0] B_IDLE = 4'd0, B_PROBE = 4'd1, B_PWAIT = 4'd2, B_HDR = 4'd3,
                     B_HWAIT = 4'd4, B_CRC = 4'd5, B_CWAIT = 4'd6, B_FEED = 4'd7,
                     B_FIN = 4'd8, B_INV = 4'd9;

    reg [3:0]  st;
    reg [1:0]  try;
    reg [2:0]  hw;                      // header word index
    reg [23:0] length;
    reg        len_ok;                  // LENGTH fits the 16 MB window
    reg [31:0] crc_exp;
    reg [23:0] pos;                     // body offset read so far
    reg [2:0]  fed;                     // bytes of this word fed
    reg [2:0]  nb;                      // bytes of this word to feed

    wire [23:0] body_end = 24'h20 + length;
    // entry in the body (XIP) or in SRAM below the program registers
    wire entry_ok = (entry[31:24] == 8'h20 && entry[23:0] >= 24'h20 && entry[23:0] < body_end) ||
                    entry < 32'h0000_0780;
    wire image_ok = len_ok && crc_value == crc_exp && entry_ok;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            st <= B_IDLE; try <= 2'd0; hw <= 3'd0; length <= 24'd0; len_ok <= 1'b0; crc_exp <= 32'd0;
            pos <= 24'd0; fed <= 3'd0; nb <= 3'd0;
            awidth <= 2'd2; inval <= 1'b0; rd_req <= 1'b0; rd_adr <= 24'd0;
            crc_init <= 1'b0; crc_valid <= 1'b0; crc_byte <= 8'd0;
            busy <= 1'b0; mem_found <= 1'b0; addr_ok <= 1'b0; cfg_addr <= 7'h0C;
            trim_ok <= 1'b0; cfg_trim <= 6'd32; img_valid <= 1'b0; img_bad <= 1'b0;
            entry <= 32'd0; protect <= 24'd0;
        end else begin
            inval     <= 1'b0;
            crc_init  <= 1'b0;
            crc_valid <= 1'b0;
            if (rd_ack) rd_req <= 1'b0;
            case (st)
            B_IDLE:
                if (start) begin
                    busy <= 1'b1;
                    mem_found <= 1'b0; img_valid <= 1'b0; img_bad <= 1'b0;
                    try <= 2'd0;
                    awidth <= 2'd2;
                    inval <= 1'b1;
                    st <= B_INV;
                end
            B_INV: st <= B_PROBE;                // width settles, buffers cleared
            B_PROBE: begin
                rd_req <= 1'b1; rd_adr <= 24'd0;
                st <= B_PWAIT;
            end
            B_PWAIT:
                if (rd_ack) begin
                    if (rd_data == MAGIC) begin
                        mem_found <= 1'b1;
                        hw <= 3'd1;
                        st <= B_HDR;
                    end else if (try == 2'd2) begin
                        st <= B_FIN;             // no memory, or blank
                    end else begin
                        try <= try + 1'b1;
                        awidth <= (try == 2'd0) ? 2'd3 : 2'd1;
                        inval <= 1'b1;
                        st <= B_INV;
                    end
                end
            B_HDR: begin
                rd_req <= 1'b1; rd_adr <= {19'd0, hw, 2'b00};
                st <= B_HWAIT;
            end
            B_HWAIT:
                if (rd_ack) begin
                    case (hw)
                    3'd1: begin length <= rd_data[23:0]; len_ok <= rd_data <= 32'h00FF_FFE0; end
                    3'd2: entry   <= rd_data;
                    3'd3: crc_exp <= rd_data;
                    default: begin
                        addr_ok  <= rd_data[15:8] == ~rd_data[7:0] &&
                                    rd_data[7:0] >= 8'h08 && rd_data[7:0] <= 8'h77;
                        cfg_addr <= rd_data[6:0];
                        trim_ok  <= rd_data[31:24] == ~rd_data[23:16];
                        cfg_trim <= rd_data[21:16];
                    end
                    endcase
                    if (hw == 3'd4) begin
                        crc_init <= 1'b1;
                        pos <= 24'h20;
                        st <= len_ok ? B_CRC : B_FIN;
                    end else begin
                        hw <= hw + 1'b1;
                        st <= B_HDR;
                    end
                end
            B_CRC:
                if (pos >= body_end) st <= B_FIN;
                else begin
                    rd_req <= 1'b1; rd_adr <= pos;
                    st <= B_CWAIT;
                end
            B_CWAIT:
                if (rd_ack) begin
                    fed <= 3'd0;
                    nb <= (body_end - pos >= 24'd4) ? 3'd4 : {1'b0, body_end[1:0]};
                    st <= B_FEED;
                end
            B_FEED:
                if (!crc_busy && !crc_valid) begin
                    if (fed == nb) begin
                        pos <= pos + 24'd4;
                        st <= B_CRC;
                    end else begin
                        crc_byte  <= rd_data[fed[1:0]*8 +: 8];    // held by the SPI controller
                        crc_valid <= 1'b1;
                        fed <= fed + 1'b1;
                    end
                end
            B_FIN: if (!crc_busy && !crc_valid) begin
                if (mem_found) begin
                    img_valid <= image_ok;
                    img_bad   <= !image_ok;
                    protect   <= (body_end + 24'hFF) & 24'hFFFF00;
                end else begin
                    protect <= 24'd0;
                    addr_ok <= 1'b0;
                    trim_ok <= 1'b0;
                end
                busy <= 1'b0;
                st <= B_IDLE;
            end
            default: st <= B_IDLE;
            endcase
        end

endmodule

`default_nettype wire
