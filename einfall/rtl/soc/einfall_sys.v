// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_sys: SYS (identification, reset cause, interrupts, clock, boot
// status, sleep) and TIMER (mtime, mtimecmp, msip, tick rate).
//
// Register access: req held until a one-cycle ack (dropped on the ack
// edge); 32-bit word accesses. A read of SYS.SLEEP holds its ack until a
// wake event, a timeout or a master's request, with `sleeping` high in the
// meantime (the SoC then stops the CPU clock and the SPI memory).

`timescale 1ns/1ps
`default_nettype none

module einfall_sys #(
    parameter [7:0] REV = 8'h00,        // 0 = gateware
    parameter [7:0] W   = 8'd1          // CPU datapath width
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        prst_n,          // all but the trim: also reset by RUN

    input  wire        req,
    input  wire        tsel,            // 0: SYS block, 1: TIMER block
    input  wire        we,
    input  wire [7:2]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,           // valid with ack

    input  wire [7:0]  irq_src,         // pending peripheral events (7: Rasterfall)
    output wire        irq_ext,
    output wire        irq_timer,
    output wire        irq_soft,

    input  wire [5:0]  rstcause,        // kept by the reset block
    output reg  [5:0]  rstcause_clr,
    output reg         swreset,

    input  wire        trim_load,       // from the configuration block
    input  wire [5:0]  trim_in,
    output reg  [5:0]  trim,
    output reg         clk_sel,
    input  wire        ext_clk_ok,
    output reg  [2:0]  cpudiv,

    input  wire [9:0]  boot_status,

    input  wire        halt_req,        // a master halts or programs the chip
    output reg         sleeping
);
    localparam [31:0] ID = 32'h4541_534C;   // "LSAE" as bytes 4C 53 41 45

    // ---------------- registers ----------------
    reg  [7:0]  irq_en;
    reg  [8:0]  wake;                   // bits 7:0 sources, bit 8 timer
    reg  [31:0] timeout;
    reg         lost;
    reg  [63:0] mtime, mtimecmp;
    reg         msip;
    reg  [31:0] tickinc, tacc;
    reg         tcy;                    // carry from the low half of tacc
    reg  [31:0] tleft;                  // sleep ticks left
    reg         tick;
    reg  [10:0] why_q;                  // result of the last SLEEP

    // read data: from the current state, taken by the bus with ack
    always @(*) begin
        rdata = 32'd0;
        if (!tsel) case (adr)
            6'h00: rdata = ID;
            6'h01: rdata = {15'd0, 1'b0, W, REV};
            6'h02: rdata = {26'd0, rstcause};
            6'h04: rdata = {24'd0, irq_src};
            6'h05: rdata = {24'd0, irq_en};
            6'h06: rdata = {17'd0, cpudiv, 1'b0, lost, ext_clk_ok, clk_sel, 2'b00, trim};
            6'h07: rdata = {22'd0, boot_status};
            6'h08: rdata = {23'd0, wake};
            6'h09: rdata = timeout;
            6'h0A: rdata = {14'd0, why_q[10:9], 7'd0, why_q[8:0]};
            default: ;
        endcase else case (adr)
            6'h00: rdata = mtime[31:0];
            6'h01: rdata = mtime[63:32];
            6'h02: rdata = mtimecmp[31:0];
            6'h03: rdata = mtimecmp[63:32];
            6'h04: rdata = {31'd0, msip};
            6'h05: rdata = tickinc;
            default: ;
        endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    assign irq_ext   = |(irq_src & irq_en);
    assign irq_timer = mtime >= mtimecmp;
    assign irq_soft  = msip;

    // ---------------- tick and mtime ----------------
    // 32-bit phase accumulator in two 16-bit halves: the low half's carry
    // enters the high half one clock later (ASIC timing). The tick rate is
    // unchanged; a tick can come one clock late.
    wire [16:0] tsum_lo = {1'b0, tacc[15:0]} + {1'b0, tickinc[15:0]};
    wire [16:0] tsum_hi = {1'b0, tacc[31:16]} + {1'b0, tickinc[31:16]} + {16'd0, tcy};

    // ---------------- sleep ----------------
    wire [7:0]  wsrc   = irq_src & wake[7:0];
    wire        wtim   = irq_timer & wake[8];
    wire        tout   = timeout != 32'd0 && tleft == 32'd0;
    wire        wakeup = (|wsrc) | wtim | halt_req;
    wire [31:0] why    = {14'd0, halt_req, tout, 7'd0, wtim, wsrc};

    // the trim survives a RUN restart
    always @(posedge clk or negedge rst_n)
        if (!rst_n) trim <= 6'd32;
        else if (trim_load) trim <= trim_in;
        else if (req && !ack && !sleeping && !tsel && we && adr == 6'h06) trim <= wdata[5:0];

    always @(posedge clk or negedge prst_n)
        if (!prst_n) begin
            ack <= 1'b0; why_q <= 11'd0; irq_en <= 8'd0; wake <= 9'd0; timeout <= 32'd0;
            lost <= 1'b0; mtime <= 64'd0; mtimecmp <= 64'hFFFF_FFFF_FFFF_FFFF; msip <= 1'b0;
            tickinc <= 32'h0AAA_AAAB; tacc <= 32'd0; tcy <= 1'b0; tleft <= 32'd0; tick <= 1'b0;
            clk_sel <= 1'b0; cpudiv <= 3'd0; rstcause_clr <= 6'd0;
            swreset <= 1'b0; sleeping <= 1'b0;
        end else begin
            ack <= 1'b0;
            rstcause_clr <= 6'd0;
            swreset <= 1'b0;

            // time base
            tacc <= {tsum_hi[15:0], tsum_lo[15:0]};
            tcy  <= tsum_lo[16];
            tick <= tsum_hi[16];
            // mtime counts the registered tick (one clock after the
            // carry): the 32-bit accumulator and the 64-bit increment are
            // in separate cycles (ASIC timing)
            if (tick) mtime <= mtime + 64'd1;

            // sleeping: wait for a wake event or the timeout
            if (sleeping) begin
                if (tick && tleft != 32'd0) tleft <= tleft - 1'b1;
                if (wakeup || tout) begin
                    sleeping <= 1'b0;
                    why_q <= {why[17:16], why[8:0]};
                    ack <= 1'b1;
                end
            end else if (req && !ack) begin
                ack <= 1'b1;
                if (!tsel) begin
                    case (adr)
                    6'h02: begin
                        
                        if (we) rstcause_clr <= wdata[5:0];
                    end
                    6'h03: if (we && wdata == 32'h5253_5421) swreset <= 1'b1;
                    6'h05: begin if (we) irq_en <= wdata[7:0]; end
                    6'h06: begin
                        
                        if (we) begin
                            clk_sel <= wdata[8] & ext_clk_ok;
                            if (wdata[10]) lost <= 1'b0;
                            cpudiv  <= wdata[14:12];
                        end
                    end
                    6'h08: begin if (we) wake <= wdata[8:0]; end
                    6'h09: begin if (we) timeout <= wdata; end
                    6'h0A: if (!we) begin
                        if (wakeup) begin
                            why_q <= {why[17:16], why[8:0]};   // already pending: no sleep
                        end else begin
                            ack <= 1'b0;            // hold the bus until woken
                            sleeping <= 1'b1;
                            tleft <= timeout;
                        end
                    end
                    default: ;
                    endcase
                end else begin
                    case (adr)
                    6'h00: begin  if (we) mtime[31:0]  <= wdata; end
                    6'h01: begin if (we) mtime[63:32] <= wdata; end
                    6'h02: begin  if (we) mtimecmp[31:0]  <= wdata; end
                    6'h03: begin if (we) mtimecmp[63:32] <= wdata; end
                    6'h04: begin if (we) msip <= wdata[0]; end
                    6'h05: begin if (we) tickinc <= wdata; end
                    default: ;
                    endcase
                end
            end
        end
endmodule

`default_nettype wire
