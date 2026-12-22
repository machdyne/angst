// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_uart: 8N1 UART with autobaud (datasheet "UART").
//
// Bit timing is kept in sixteenths of a clock (BAUD, reset 0xD05 = 208.3
// clocks). With CTRL.AUTO the receiver times the start bit: if the line
// rises after c clocks and c is within +-12 % of the bit time (or this is
// the first character after reset), the first data bit was 1, the start
// bit was c clocks long, and BAUD becomes 16c. The first character after
// reset is not sampled before its start bit has ended, so any rate works. Sampling is rescheduled to
// the new rate at that edge, so the measured character itself is received
// correctly.
//
// While `listen` is set (the boot window) the receiver runs on C without
// the pin being claimed; characters are not stored, a CR (0x0D) sets
// `wake`.

`timescale 1ns/1ps
`default_nettype none

module einfall_uart (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req,
    input  wire        we,
    input  wire [5:0]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,           // valid with ack
    output wire        irq,
    input  wire        rx_en,           // C is the UART RX
    input  wire        listen,          // boot window
    input  wire        rx,              // synchronized C
    output reg         tx,
    output reg         wake             // CR seen while listening (sticky)
);
    // ---------------- registers ----------------
    reg [19:0] baud;                    // bit time, 16.4 fixed point (clocks)
    reg        auto, rie, tie, first;
    reg        ovr, ferr, meas;

    // ---------------- receive FIFO ----------------
    reg [7:0]  fifo [0:7];
    reg [2:0]  wp, rp;
    reg [3:0]  cnt;

    // ---------------- receiver ----------------
    // bc counts down the time to the next sample in 1/16 clocks; reloading
    // with BAUD keeps the fraction. mc counts clocks since the start edge.
    localparam R_IDLE = 2'd0, R_START = 2'd1, R_BITS = 2'd2;
    reg [1:0]  rs;
    reg [19:0] bc;
    reg [15:0] mc;
    reg [3:0]  k;                       // 1..8 data, 9 stop
    reg [7:0]  sh;
    reg        rx_d, rose;
    wire       rx_on = rx_en || listen;
    wire       bev   = bc < 20'd16;     // sampling point reached
    wire [19:0] bnext = bc - 20'd16;

    // start bit of mc clocks within +-12.5 % of BAUD (1/16 clocks)
    wire [15:0] bw    = baud[19:4];
    wire [15:0] blo   = bw - {3'd0, bw[15:3]};
    wire [15:0] bhi   = bw + {3'd0, bw[15:3]};
    wire        accept = auto && (first || (mc >= blo && mc <= bhi)) && mc >= 16'd8;
    wire        edge_r = !rx_d && rx && !rose;

    reg  [8:0] byte_o; reg push;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            rs <= R_IDLE; bc <= 20'd0; mc <= 16'd0; k <= 4'd0; sh <= 8'd0;
            rx_d <= 1'b1; rose <= 1'b0; push <= 1'b0; byte_o <= 9'd0;
            baud <= 20'hD05; first <= 1'b1; meas <= 1'b0; wake <= 1'b0;
        end else begin
            rx_d <= rx;
            push <= 1'b0;
            if (req && !ack && we && adr == 6'h02) baud <= wdata[19:0];
            if (req && !ack && we && adr == 6'h01 && wdata[8]) meas <= 1'b0;
            if (mc != 16'hFFFF) mc <= mc + 1'b1;
            bc <= bnext;
            if (!rx_on) rs <= R_IDLE;
            else case (rs)
            R_IDLE: begin
                bc <= {1'b0, baud[19:1]};
                mc <= 16'd1;
                rose <= 1'b0;
                if (rx_d && !rx) rs <= R_START;         // falling edge: start bit
            end
            R_START:
                if (edge_r) begin                       // line rises in the start bit
                    rose <= 1'b1;
                    if (accept) begin
                        baud <= {mc, 4'd0}; first <= 1'b0; meas <= 1'b1;
                        bc <= {1'b0, mc, 3'd0};          // middle of data bit 0
                        k <= 4'd1; rs <= R_BITS;
                    end else if (!bev) rs <= R_IDLE;    // glitch
                end else if (auto && first) begin       // first character: wait for the edge
                    bc <= bc;
                    if (mc == 16'hFFFF) rs <= R_IDLE;   // held low: give up
                end else if (bev) begin                 // middle of the start bit
                    bc <= bnext + baud;
                    if (rx) rs <= R_IDLE;               // false start
                    else begin k <= 4'd1; rs <= R_BITS; end
                end
            default:                                    // R_BITS
                if (edge_r && k == 4'd1) begin          // end of the start bit
                    rose <= 1'b1;
                    if (accept) begin
                        baud <= {mc, 4'd0}; first <= 1'b0; meas <= 1'b1;
                        bc <= {1'b0, mc, 3'd0};
                    end
                end else if (bev) begin
                    bc <= bnext + baud;
                    if (k == 4'd9) begin
                        rs <= R_IDLE;
                        byte_o <= {!rx, sh};            // framing error flag, data
                        push <= 1'b1;
                        if (rx && listen && sh == 8'h0D) wake <= 1'b1;
                    end else begin
                        sh <= {rx, sh[7:1]};
                        k  <= k + 1'b1;
                        if (k == 4'd1) rose <= 1'b1;
                    end
                end
            endcase
        end

    // ---------------- transmitter ----------------
    reg [7:0]  thr;
    reg        thr_full, tbusy;
    reg [8:0]  tsh;
    reg [3:0]  tk;
    reg [19:0] tbc;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            tx <= 1'b1; tbusy <= 1'b0; tsh <= 9'h1FF; tk <= 4'd0; tbc <= 20'd0;
        end else if (tbusy) begin
            tbc <= tbc - 20'd16;
            if (tbc < 20'd16) begin
                tbc <= tbc - 20'd16 + baud;
                if (tk == 4'd9) begin tbusy <= 1'b0; tx <= 1'b1; end
                else begin tx <= tsh[0]; tsh <= {1'b1, tsh[8:1]}; tk <= tk + 1'b1; end
            end
        end else if (thr_full) begin                    // start bit now
            tbusy <= 1'b1; tx <= 1'b0; tsh <= {1'b1, thr}; tk <= 4'd0; tbc <= baud;
        end

    // ---------------- bus ----------------
    assign irq = (rie && cnt != 4'd0) || (tie && !thr_full);

    // read data: from the current state, taken by the bus with ack; a DATA
    // read pops the FIFO with ack, after the bus has taken the byte
    always @(*) begin
        rdata = 32'd0;
        case (adr)
        6'h00: rdata = cnt != 4'd0 ? {24'd0, fifo[rp]} : 32'd0;
        6'h01: rdata = {23'd0, meas, ferr, ovr, !thr_full, tbusy || thr_full, cnt};
        6'h02: rdata = {12'd0, baud};
        6'h03: rdata = {29'd0, tie, rie, auto};
        default: ;
        endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    wire pushed = push && !listen && cnt != 4'd8;
    wire popped = ack && !we && adr == 6'h00 && cnt != 4'd0;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            ack <= 1'b0; auto <= 1'b1; rie <= 1'b0; tie <= 1'b0;
            ovr <= 1'b0; ferr <= 1'b0; wp <= 3'd0; rp <= 3'd0; cnt <= 4'd0;
            thr <= 8'd0; thr_full <= 1'b0;
        end else begin
            ack <= 1'b0;
            if (!tbusy && thr_full) thr_full <= 1'b0;   // taken by the shifter
            // receive
            if (push && !listen) begin
                if (byte_o[8]) ferr <= 1'b1;
                if (cnt == 4'd8) ovr <= 1'b1;
                else begin fifo[wp] <= byte_o[7:0]; wp <= wp + 1'b1; end
            end
            if (popped) rp <= rp + 1'b1;
            cnt <= cnt + (pushed ? 4'd1 : 4'd0) - (popped ? 4'd1 : 4'd0);
            if (req && !ack) begin
                ack <= 1'b1;
                case (adr)
                6'h00: if (we && !thr_full) begin thr <= wdata[7:0]; thr_full <= 1'b1; end
                6'h01: if (we) begin
                    if (wdata[6]) ovr <= 1'b0;
                    if (wdata[7]) ferr <= 1'b0;
                end
                6'h03: if (we) begin auto <= wdata[0]; rie <= wdata[1]; tie <= wdata[2]; end
                default: ;
                endcase
            end
        end
endmodule

`default_nettype wire
