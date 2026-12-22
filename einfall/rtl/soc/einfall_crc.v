// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_crc: bit-serial CRC engine, one bit per clock (a byte in 8).
//   mode 0: CRC-32 (IEEE 802.3): reflected, polynomial 0x04C11DB7,
//           initial and final value 0xFFFFFFFF
//   mode 1: CRC-16/CCITT-FALSE: polynomial 0x1021, initial 0xFFFF
// Used by the boot image check and the CRC peripheral.

`timescale 1ns/1ps
`default_nettype none

module einfall_crc (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        init,            // restart (mode sampled here)
    input  wire        mode_in,
    input  wire        in_valid,        // one byte; ignored while busy
    input  wire [7:0]  in_byte,
    output wire        busy,
    output wire [31:0] value            // final value applied
);
    reg        mode;
    reg [31:0] crc;
    reg [7:0]  sh;
    reg [3:0]  n;                       // bits left

    assign busy  = n != 4'd0;
    assign value = mode ? {16'd0, crc[15:0]} : ~crc;

    wire b32 = sh[0];                   // CRC-32: LSB first
    wire b16 = sh[7];                   // CRC-16: MSB first
    wire f32 = crc[0] ^ b32;
    wire f16 = crc[15] ^ b16;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            mode <= 1'b0; crc <= 32'hFFFF_FFFF; sh <= 8'd0; n <= 4'd0;
        end else if (init) begin
            mode <= mode_in;
            crc  <= mode_in ? 32'h0000_FFFF : 32'hFFFF_FFFF;
            n    <= 4'd0;
        end else if (n != 4'd0) begin
            n <= n - 1'b1;
            if (mode) begin
                crc[15:0] <= {crc[14:0], 1'b0} ^ (f16 ? 16'h1021 : 16'h0000);
                sh <= {sh[6:0], 1'b0};
            end else begin
                crc <= {1'b0, crc[31:1]} ^ (f32 ? 32'hEDB8_8320 : 32'h0);
                sh <= {1'b0, sh[7:1]};
            end
        end else if (in_valid) begin
            sh <= in_byte;
            n  <= 4'd8;
        end
endmodule

`default_nettype wire
