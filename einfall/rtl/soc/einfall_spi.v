// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_spi: SPI memory controller (mode 0, SCK = clk/2).
//
// Word reads for execute in place and loads: the controller keeps one READ
// command open while accesses are sequential, holds the last word read
// (so both halves of a word cost one read) and prefetches the next 32
// bits, no more. A jump to another address closes the command and opens a
// new one. close_req (sleep) ends the open command.
//
// Writes: WREN, WRITE with the enabled bytes, then RDSR until the write is
// complete (F-RAM: at once; EEPROM: a few ms). Buffers are invalidated.
//
// Requests are levels held until the matching one-cycle ack; the
// requester drops them on the ack edge.
//
// Raw access (loader pass-through, unlocked firmware): with raw_mode set
// the open command is closed, raw_sel drives MCS and each raw_req shifts
// one byte.
//
// Address width awidth: 1, 2 or 3 bytes; with 1 byte, address bit 8 goes
// into bit 3 of the command (4-Kbit parts).
//
// rdcnt counts data bytes read from the memory array (fetches, loads,
// prefetches), for measuring F-RAM read wear.

`timescale 1ns/1ps
`default_nettype none

module einfall_spi (
    input  wire        clk,
    input  wire        rst_n,

    output reg         mcs_n,
    output reg         msck,
    output reg         mosi,
    input  wire        miso,

    input  wire [1:0]  awidth,

    input  wire        rd_req,
    input  wire [23:0] rd_adr,          // byte offset, word aligned
    output reg         rd_ack,
    output wire [31:0] rd_data,         // the word buffer: valid from rd_ack until the next read

    input  wire        wr_req,
    input  wire [23:0] wr_adr,          // word aligned
    input  wire [3:0]  wr_be,           // contiguous lanes
    input  wire [31:0] wr_data,
    output reg         wr_ack,

    input  wire        raw_mode,
    input  wire        raw_sel,
    input  wire        raw_req,
    input  wire [7:0]  raw_tx,
    output reg         raw_ack,
    output reg  [7:0]  raw_rx,

    input  wire        close_req,
    input  wire        inval,           // invalidate buffers, close the command
                                        // (memory or address width changed)

    output reg  [31:0] rdcnt,
    input  wire        rdcnt_we,
    input  wire [31:0] rdcnt_wd
);
    // ---------------- byte shifter ----------------
    reg        sh_go, sh_busy;
    reg  [7:0] sh_tx, sh_rx;
    reg  [3:0] sh_cnt;                  // 16 half-bit steps
    reg        sh_done;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            sh_busy <= 1'b0; sh_cnt <= 4'd0; sh_rx <= 8'd0; sh_done <= 1'b0;
            msck <= 1'b0; mosi <= 1'b0;
        end else begin
            sh_done <= 1'b0;
            if (sh_go && !sh_busy) begin
                sh_busy <= 1'b1;
                sh_cnt  <= 4'd0;
                mosi    <= sh_tx[7];
                msck    <= 1'b0;
            end else if (sh_busy) begin
                sh_cnt <= sh_cnt + 1'b1;
                if (!sh_cnt[0]) begin           // rising edge: sample
                    msck  <= 1'b1;
                    sh_rx <= {sh_rx[6:0], miso};
                end else begin                  // falling edge: next bit
                    msck <= 1'b0;
                    if (sh_cnt == 4'd15) begin
                        sh_busy <= 1'b0;
                        sh_done <= 1'b1;
                    end else
                        mosi <= sh_tx[6 - sh_cnt[3:1]];
                end
            end
        end

    // ---------------- buffers ----------------
    reg        wb_v, pb_v;
    reg [23:0] wb_tag, pb_tag;
    reg [31:0] wb_dat, pb_dat;
    reg        st_open;                 // READ command open
    reg [23:0] st_next;                 // offset of the next byte it delivers

    // ---------------- sequencer ----------------
    localparam [3:0] Q_IDLE = 4'd0, Q_SEND = 4'd2, Q_RDW = 4'd3,
                     Q_PREF = 4'd4, Q_WREN = 4'd5, Q_WCMD = 4'd6, Q_POLL = 4'd7,
                     Q_RAW  = 4'd8, Q_GAP = 4'd9;
    reg [3:0]  q, q_after;
    reg [2:0]  idx;                     // byte index within a phase
    reg [2:0]  nsend;                   // bytes to send (cmd + address)
    reg [31:0] acc;
    reg [1:0]  gap;
    reg [2:0]  wlane, wlast;            // write lanes

    wire [7:0] rd_op = (awidth == 2'd1) ? {4'b0000, rd_adr[8], 3'b011} : 8'h03;
    wire [7:0] wr_op = (awidth == 2'd1) ? {4'b0000, wr_adr[8], 3'b010} : 8'h02;
    assign rd_data = wb_dat;

    // command/address byte i (0 = opcode)
    function [7:0] cab;
        input [2:0]  i;
        input [7:0]  op;
        input [23:0] a;
        input [1:0]  w;
        begin
            if (i == 3'd0) cab = op;
            else case ({1'b0, w} - (i - 3'd1))  // remaining address bytes
                3'd3: cab = a[23:16];
                3'd2: cab = a[15:8];
                default: cab = a[7:0];
            endcase
        end
    endfunction

    wire wb_hit = wb_v && wb_tag == rd_adr;
    wire pb_hit = pb_v && pb_tag == rd_adr;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            mcs_n <= 1'b1; q <= Q_IDLE; q_after <= Q_IDLE; idx <= 3'd0; nsend <= 3'd0;
            acc <= 32'd0; gap <= 2'd0;
            wb_v <= 1'b0; pb_v <= 1'b0; wb_tag <= 24'd0; pb_tag <= 24'd0;
            wb_dat <= 32'd0; pb_dat <= 32'd0; st_open <= 1'b0; st_next <= 24'd0;
            rd_ack <= 1'b0; wr_ack <= 1'b0; raw_ack <= 1'b0;
            raw_rx <= 8'd0; sh_go <= 1'b0; sh_tx <= 8'd0; rdcnt <= 32'd0;
            wlane <= 3'd0; wlast <= 3'd0;
        end else begin
            rd_ack  <= 1'b0;
            wr_ack  <= 1'b0;
            raw_ack <= 1'b0;
            sh_go   <= 1'b0;
            if (rdcnt_we) rdcnt <= rdcnt_wd;
            if (inval) begin
                wb_v <= 1'b0; pb_v <= 1'b0;
                if (q == Q_IDLE && !raw_mode) begin st_open <= 1'b0; mcs_n <= 1'b1; end
            end

            if (q == Q_IDLE && !raw_mode && !st_open) mcs_n <= 1'b1;  // raw select ended

            case (q)
            Q_IDLE:
                if (raw_mode && st_open) begin   // close the read command first
                    st_open <= 1'b0;
                    mcs_n   <= 1'b1;
                    q <= Q_GAP; gap <= 2'd2; q_after <= Q_IDLE;
                end else if (raw_mode) begin
                    mcs_n   <= !raw_sel;
                    if (raw_req && !raw_ack) begin
                        sh_tx <= raw_tx;
                        sh_go <= 1'b1;
                        q     <= Q_RAW;
                    end
                end else if (wr_req && !wr_ack) begin
                    wb_v <= 1'b0; pb_v <= 1'b0;
                    st_open <= 1'b0;
                    mcs_n <= 1'b1;
                    q     <= Q_GAP; gap <= 2'd2; q_after <= Q_WREN;
                end else if (rd_req && !rd_ack && !inval) begin
                    if (wb_hit) begin
                        rd_ack  <= 1'b1;
                    end else if (pb_hit) begin
                        wb_v <= 1'b1; wb_tag <= pb_tag; wb_dat <= pb_dat; pb_v <= 1'b0;
                        rd_ack  <= 1'b1;
                        if (st_open && st_next == pb_tag + 24'd4) begin
                            q <= Q_PREF; idx <= 3'd0;
                            sh_tx <= 8'h00; sh_go <= 1'b1;
                        end
                    end else if (st_open && st_next == rd_adr) begin
                        idx <= 3'd0;
                        sh_tx <= 8'h00; sh_go <= 1'b1;
                        q <= Q_RDW;
                    end else begin
                        st_open <= 1'b0;
                        mcs_n <= 1'b1;
                        q     <= Q_GAP; gap <= 2'd2; q_after <= Q_SEND;
                    end
                end else if (close_req && st_open) begin
                    st_open <= 1'b0;
                    mcs_n   <= 1'b1;
                end

            Q_GAP:                              // CS high for a few cycles
                if (gap != 2'd0) gap <= gap - 1'b1;
                else begin
                    mcs_n <= q_after == Q_IDLE;
                    idx   <= 3'd0;
                    q     <= q_after;
                    if (q_after == Q_SEND) begin
                        nsend <= {1'b0, awidth} + 3'd1;
                        sh_tx <= rd_op; sh_go <= 1'b1;
                    end else if (q_after == Q_WREN) begin
                        sh_tx <= 8'h06; sh_go <= 1'b1;
                    end else if (q_after == Q_WCMD) begin
                        nsend <= {1'b0, awidth} + 3'd1;
                        sh_tx <= wr_op; sh_go <= 1'b1;
                    end else if (q_after == Q_POLL) begin
                        sh_tx <= 8'h05; sh_go <= 1'b1;
                    end
                end

            Q_SEND:                             // READ command and address
                if (sh_done) begin
                    if (idx + 3'd1 == nsend) begin
                        st_open <= 1'b1;
                        st_next <= rd_adr;   // held by the requester
                        idx <= 3'd0;
                        sh_tx <= 8'h00; sh_go <= 1'b1;
                        q <= Q_RDW;
                    end else begin
                        idx <= idx + 1'b1;
                        sh_tx <= cab(idx + 3'd1, rd_op, rd_adr, awidth); sh_go <= 1'b1;
                    end
                end

            Q_RDW, Q_PREF:                      // four data bytes, LSB first
                if (sh_done) begin
                    rdcnt <= rdcnt + 1'b1;
                    acc   <= {sh_rx, acc[31:8]};
                    if (idx == 3'd3) begin
                        st_next <= st_next + 24'd4;
                        if (q == Q_RDW) begin
                            wb_v <= 1'b1; wb_tag <= st_next; wb_dat <= {sh_rx, acc[31:8]};
                            rd_ack  <= 1'b1;
                            // prefetch the next word
                            idx <= 3'd0;
                            sh_tx <= 8'h00; sh_go <= 1'b1;
                            q <= Q_PREF;
                        end else begin
                            pb_v <= 1'b1; pb_tag <= st_next; pb_dat <= {sh_rx, acc[31:8]};
                            q <= Q_IDLE;
                        end
                    end else begin
                        idx <= idx + 1'b1;
                        sh_tx <= 8'h00; sh_go <= 1'b1;
                    end
                end

            Q_WREN:
                if (sh_done) begin
                    mcs_n <= 1'b1;
                    q <= Q_GAP; gap <= 2'd2; q_after <= Q_WCMD;
                end

            Q_WCMD:                             // WRITE, address, data lanes
                if (sh_done) begin
                    if (idx + 3'd1 < nsend) begin
                        idx <= idx + 1'b1;
                        sh_tx <= cab(idx + 3'd1, wr_op,
                                     {wr_adr[23:2], (wr_be[0] ? 2'd0 : wr_be[1] ? 2'd1 : wr_be[2] ? 2'd2 : 2'd3)},
                                     awidth);
                        sh_go <= 1'b1;
                        if (idx + 3'd1 == nsend - 3'd1) begin
                            wlane <= wr_be[0] ? 3'd0 : wr_be[1] ? 3'd1 : wr_be[2] ? 3'd2 : 3'd3;
                            wlast <= wr_be[3] ? 3'd3 : wr_be[2] ? 3'd2 : wr_be[1] ? 3'd1 : 3'd0;
                        end
                    end else if (idx + 3'd1 == nsend) begin
                        idx <= idx + 1'b1;
                        sh_tx <= wr_data[wlane*8 +: 8]; sh_go <= 1'b1;
                    end else if (wlane != wlast) begin
                        wlane <= wlane + 1'b1;
                        sh_tx <= wr_data[(wlane + 3'd1)*8 +: 8]; sh_go <= 1'b1;
                    end else begin
                        mcs_n <= 1'b1;
                        q <= Q_GAP; gap <= 2'd2; q_after <= Q_POLL;
                    end
                end

            Q_POLL:                             // RDSR until WIP = 0
                if (sh_done) begin
                    if (idx == 3'd0) begin
                        idx <= 3'd1;
                        sh_tx <= 8'h00; sh_go <= 1'b1;
                    end else if (sh_rx[0]) begin
                        sh_tx <= 8'h00; sh_go <= 1'b1;
                    end else begin
                        mcs_n  <= 1'b1;
                        wr_ack <= 1'b1;
                        q <= Q_IDLE;
                    end
                end

            Q_RAW:
                if (sh_done) begin
                    raw_rx  <= sh_rx;
                    raw_ack <= 1'b1;
                    q <= Q_IDLE;
                end

            default: q <= Q_IDLE;
            endcase
        end
endmodule

`default_nettype wire
