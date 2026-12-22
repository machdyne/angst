// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// nudel_regfile: Nudel register file, one W-bit digit per word.
//
// Slots 0..15 are x0..x15, slots 16..18 hold the CSRs that need 32 bits
// (16 mscratch, 17 mepc, 18 mtvec). A register is N = 32/W words deep;
// word address = {slot, digit}. Two synchronous read ports, one write port.
// Slot 0 is never written and always reads 0.
//
// On the FPGA this maps to block RAM (two copies, one per read port); on
// the ASIC it becomes flip-flops.

`timescale 1ns/1ps
`default_nettype none

module nudel_regfile #(
    parameter W     = 1,            // 1, 2, 4, 8 or 16
    parameter NSLOT = 19,
    // derived; do not override
    parameter N     = 32 / W,
    parameter DW    = (N > 1) ? $clog2(N) : 1    // digit index width
) (
    input  wire              clk,
    input  wire              en,     // read registers and write advance only when 1
    // read port A
    input  wire [4:0]        a_slot,
    input  wire [DW-1:0]     a_dig,
    output wire [W-1:0]      a_q,
    // read port B
    input  wire [4:0]        b_slot,
    input  wire [DW-1:0]     b_dig,
    output wire [W-1:0]      b_q,
    // write port
    input  wire              we,
    input  wire [4:0]        w_slot,
    input  wire [DW-1:0]     w_dig,
    input  wire [W-1:0]      w_d
);
    localparam DB = (N > 1) ? $clog2(N) : 0;   // digit bits in the address
    localparam DEPTH = NSLOT * N;
    localparam AW    = $clog2(DEPTH);

    reg [W-1:0] mem [0:DEPTH-1];
    reg [W-1:0] qa, qb;
    reg         za, zb;

    // word address = slot * N + digit
    /* verilator lint_off UNUSEDSIGNAL */
    /* verilator lint_off WIDTHEXPAND */
    wire [15:0] a_t = (DB == 0) ? {11'd0, a_slot} : (({11'd0, a_slot} << DB) | a_dig);
    wire [15:0] b_t = (DB == 0) ? {11'd0, b_slot} : (({11'd0, b_slot} << DB) | b_dig);
    wire [15:0] w_t = (DB == 0) ? {11'd0, w_slot} : (({11'd0, w_slot} << DB) | w_dig);
    /* verilator lint_on WIDTHEXPAND */
    /* verilator lint_on UNUSEDSIGNAL */
    wire [AW-1:0] a_adr = a_t[AW-1:0], b_adr = b_t[AW-1:0], w_adr = w_t[AW-1:0];

`ifdef NUDEL_SIM
    integer i;
    initial for (i = 0; i < DEPTH; i = i + 1) mem[i] = {W{1'b0}};
`endif

    always @(posedge clk)
        if (en) begin
            if (we && w_slot != 5'd0) mem[w_adr] <= w_d;
            qa <= mem[a_adr];
            qb <= mem[b_adr];
            za <= a_slot == 5'd0;
            zb <= b_slot == 5'd0;
        end

    assign a_q = za ? {W{1'b0}} : qa;
    assign b_q = zb ? {W{1'b0}} : qb;
endmodule

`default_nettype wire
