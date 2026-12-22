// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// nudel_rvc: expands a 16-bit RV32C instruction into the equivalent 32-bit
// instruction. Reserved and unsupported encodings (floating point, RV64
// forms, shamt[5] = 1) expand to 32'h0, which the decoder treats as
// illegal. The RV32E register limit is checked by the decoder on the
// expanded instruction.

`timescale 1ns/1ps
`default_nettype none

module nudel_rvc (
    input  wire [15:0] c,
    output reg  [31:0] x
);
    localparam [6:0] OP_LOAD = 7'b0000011, OP_STORE = 7'b0100011,
                     OP_IMM  = 7'b0010011, OP_OP    = 7'b0110011,
                     OP_LUI  = 7'b0110111, OP_JAL   = 7'b1101111,
                     OP_JALR = 7'b1100111, OP_BR    = 7'b1100011;

    // register fields
    wire [4:0] r_full  = c[11:7];          // rd / rs1
    wire [4:0] r2_full = c[6:2];           // rs2
    wire [4:0] r_hi    = {2'b01, c[9:7]};  // rd' / rs1'
    wire [4:0] r_lo    = {2'b01, c[4:2]};  // rd' / rs2'

    // immediates
    wire [11:0] imm_addi4spn = {2'b0, c[10:7], c[12:11], c[5], c[6], 2'b00};
    wire [11:0] imm_lw       = {5'b0, c[5], c[12:10], c[6], 2'b00};
    wire [11:0] imm_6        = {{7{c[12]}}, c[6:2]};
    wire [20:1] imm_j        = {{10{c[12]}}, c[8], c[10:9], c[6], c[7], c[2], c[11],
                                c[5:3]};
    wire [11:0] imm_16sp     = {{3{c[12]}}, c[4:3], c[5], c[2], c[6], 4'b0};
    wire [19:0] imm_lui      = {{15{c[12]}}, c[6:2]};
    wire [12:1] imm_b        = {{5{c[12]}}, c[6:5], c[2], c[11:10], c[4:3]};
    wire [11:0] imm_lwsp     = {4'b0, c[3:2], c[12], c[6:4], 2'b00};
    wire [11:0] imm_swsp     = {4'b0, c[8:7], c[12:9], 2'b00};

    // encoders
    function [31:0] ei;     // I-type
        input [11:0] imm; input [4:0] rs1; input [2:0] f3; input [4:0] rd; input [6:0] op;
        ei = {imm, rs1, f3, rd, op};
    endfunction
    function [31:0] es;     // S-type
        input [11:0] imm; input [4:0] rs2; input [4:0] rs1; input [2:0] f3; input [6:0] op;
        es = {imm[11:5], rs2, rs1, f3, imm[4:0], op};
    endfunction
    function [31:0] er;     // R-type
        input [6:0] f7; input [4:0] rs2; input [4:0] rs1; input [2:0] f3; input [4:0] rd; input [6:0] op;
        er = {f7, rs2, rs1, f3, rd, op};
    endfunction
    function [31:0] ej;     // J-type (imm[20:1])
        input [20:1] imm; input [4:0] rd;
        ej = {imm[20], imm[10:1], imm[11], imm[19:12], rd, OP_JAL};
    endfunction
    function [31:0] eb;     // B-type (imm[12:1])
        input [12:1] imm; input [4:0] rs1; input [2:0] f3;
        eb = {imm[12], imm[10:5], 5'd0, rs1, f3, imm[4:1], imm[11], OP_BR};
    endfunction

    always @(*) begin
        x = 32'h0;
        case ({c[1:0], c[15:13]})
        // ---------------- quadrant 0 ----------------
        5'b00_000: if (imm_addi4spn != 12'd0)                       // C.ADDI4SPN
                       x = ei(imm_addi4spn, 5'd2, 3'b000, r_lo, OP_IMM);
        5'b00_010: x = ei(imm_lw, r_hi, 3'b010, r_lo, OP_LOAD);     // C.LW
        5'b00_110: x = es(imm_lw, r_lo, r_hi, 3'b010, OP_STORE);    // C.SW
        // ---------------- quadrant 1 ----------------
        5'b01_000: x = ei(imm_6, r_full, 3'b000, r_full, OP_IMM);   // C.ADDI, C.NOP
        5'b01_001: x = ej(imm_j[20:1], 5'd1);                             // C.JAL
        5'b01_010: x = ei(imm_6, 5'd0, 3'b000, r_full, OP_IMM);     // C.LI
        5'b01_011:
            if (r_full == 5'd2) begin                               // C.ADDI16SP
                if (imm_16sp != 12'd0) x = ei(imm_16sp, 5'd2, 3'b000, 5'd2, OP_IMM);
            end else if (imm_lui != 20'd0)                          // C.LUI
                x = {imm_lui, r_full, OP_LUI};
        5'b01_100:
            case (c[11:10])
            2'b00: if (!c[12]) x = er(7'b0000000, c[6:2], r_hi, 3'b101, r_hi, OP_IMM); // C.SRLI
            2'b01: if (!c[12]) x = er(7'b0100000, c[6:2], r_hi, 3'b101, r_hi, OP_IMM); // C.SRAI
            2'b10: x = ei(imm_6, r_hi, 3'b111, r_hi, OP_IMM);                          // C.ANDI
            default:
                if (!c[12])
                    case (c[6:5])
                    2'b00: x = er(7'b0100000, r_lo, r_hi, 3'b000, r_hi, OP_OP);         // C.SUB
                    2'b01: x = er(7'b0000000, r_lo, r_hi, 3'b100, r_hi, OP_OP);         // C.XOR
                    2'b10: x = er(7'b0000000, r_lo, r_hi, 3'b110, r_hi, OP_OP);         // C.OR
                    default: x = er(7'b0000000, r_lo, r_hi, 3'b111, r_hi, OP_OP);       // C.AND
                    endcase
            endcase
        5'b01_101: x = ej(imm_j[20:1], 5'd0);                             // C.J
        5'b01_110: x = eb(imm_b[12:1], r_hi, 3'b000);                     // C.BEQZ
        5'b01_111: x = eb(imm_b[12:1], r_hi, 3'b001);                     // C.BNEZ
        // ---------------- quadrant 2 ----------------
        5'b10_000: if (!c[12])                                      // C.SLLI
                       x = er(7'b0000000, c[6:2], r_full, 3'b001, r_full, OP_IMM);
        5'b10_010: if (r_full != 5'd0)                              // C.LWSP
                       x = ei(imm_lwsp, 5'd2, 3'b010, r_full, OP_LOAD);
        5'b10_100:
            if (!c[12]) begin
                if (r2_full == 5'd0) begin
                    if (r_full != 5'd0)                             // C.JR
                        x = ei(12'd0, r_full, 3'b000, 5'd0, OP_JALR);
                end else                                            // C.MV
                    x = er(7'b0000000, r2_full, 5'd0, 3'b000, r_full, OP_OP);
            end else begin
                if (r2_full == 5'd0) begin
                    if (r_full == 5'd0) x = 32'h00100073;           // C.EBREAK
                    else x = ei(12'd0, r_full, 3'b000, 5'd1, OP_JALR); // C.JALR
                end else                                            // C.ADD
                    x = er(7'b0000000, r2_full, r_full, 3'b000, r_full, OP_OP);
            end
        5'b10_110: x = es(imm_swsp, r2_full, 5'd2, 3'b010, OP_STORE); // C.SWSP
        default: x = 32'h0;
        endcase
    end
endmodule

`default_nettype wire
