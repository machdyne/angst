// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_sechs: the minimal Sechs module in hardware.
//
//   0x00-0x08  Sechs core registers (SIG, VER, CAPS, STATUS, OK, FAULT,
//              CONTROL, ADDR)
//   0x09-0x7F  served by firmware when SECHS.CTRL.FWREGS is set and the CPU
//              runs (byte by byte, SCL stretched, 2^18-clock timeout);
//              otherwise INFO (0x09) gives a built-in text, the rest read 0
//   0x80-0xFF  program registers = SRAM 0x780-0x7FF; in programming mode the
//              loader registers (0x80-0x8F)
//
// The loader (programming mode) is a bus master, drives the CPU's debug
// port and passes bytes to the SPI memory.
//
// Firmware side (bus slave, SECHS block): CAPS, STATUS, FAULT, OKFW, CTRL,
// EVENT, IEN, WRANGE, XREG, XACK, ADDR (see the datasheet).

`timescale 1ns/1ps
`default_nettype none

module einfall_sechs #(
    parameter XTIMEOUT_LOG2 = 18
) (
    input  wire        clk,
    input  wire        rst_n,

    // pads
    input  wire        scl_i,
    input  wire        sda_i,
    output wire        scl_oe,
    output wire        sda_oe,

    // start-up
    input  wire        cfg_load,        // boot check finished: take the address
    input  wire        cfg_addr_ok,
    input  wire [6:0]  cfg_addr,
    input  wire        boot_window,
    input  wire        hw_fault,        // image check failed (FAULT 4)
    input  wire        img_valid,
    input  wire        mem_found,
    input  wire [1:0]  awidth,
    input  wire        boot_busy,
    output reg         addressed,       // pulse: restarts the boot window
    input  wire        restart,         // RUN: firmware-side registers reset

    // CPU state and control
    input  wire        cpu_running,
    input  wire        cpu_halted,      // stopped at the debug port
    output reg         halt,            // level: HALT
    output reg         prog,            // level: programming mode
    output reg         run_pulse,       // RUN: restart at the entry address
    output reg         reset_pulse,     // RESET
    output reg         check_req,       // CHECK

    // SRAM window (program registers)
    output reg         win_req,
    output reg         win_we,
    output reg  [6:0]  win_adr,
    output reg  [7:0]  win_wdata,
    input  wire        win_ack,
    input  wire [7:0]  win_rdata,

    // loader bus master
    output reg         lb_req,
    output reg         lb_we,
    output wire [31:0] lb_adr,
    output wire [3:0]  lb_be,
    output wire [31:0] lb_wdata,
    input  wire        lb_ack,
    input  wire        lb_err,
    input  wire [31:0] lb_rdata,

    // CPU debug port (used in programming mode)
    output reg         dbg_req,
    output reg         dbg_we,
    output wire        dbg_pc,
    output wire [4:0]  dbg_slot,
    output wire [31:0] dbg_wdata,
    input  wire [31:0] dbg_rdata,
    input  wire        dbg_ack,
    output reg         dbg_step,

    // SPI pass-through
    output reg         raw_sel,
    output reg         raw_req,
    output reg  [7:0]  raw_tx,
    input  wire        raw_ack,
    input  wire [7:0]  raw_rx,
    output reg         unlock,

    // firmware side
    input  wire        req,
    input  wire        we,
    input  wire [7:2]  adr,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,
    output wire        irq
);
    // ---------------- I2C byte engine ----------------
    reg  [6:0] my_addr;
    wire       ev_addr, rw, wr_req, wr_first, rd_req, ev_stop, active;
    wire [7:0] wr_byte;
    reg        wr_done, rd_done;
    reg  [7:0] rd_byte;

    einfall_i2c_slave u_i2c (
        .clk(clk), .rst_n(rst_n), .addr(my_addr),
        .scl_i(scl_i), .sda_i(sda_i), .scl_oe(scl_oe), .sda_oe(sda_oe),
        .ev_addr(ev_addr), .rw(rw), .wr_req(wr_req), .wr_byte(wr_byte),
        .wr_first(wr_first), .wr_done(wr_done), .rd_req(rd_req),
        .rd_done(rd_done), .rd_byte(rd_byte), .ev_stop(ev_stop), .active(active)
    );

    // ---------------- firmware-side registers ----------------
    reg [4:0]  fw_caps;
    reg [2:0]  fw_stat;                 // STATUS bits 3, 4, 6
    reg [7:0]  fw_fault;
    reg        fw_ok4;
    reg        fwregs;
    reg [7:0]  evt;                     // 6 HALT, 7 RUN (SOFTCTL)
    reg [7:0]  ien;
    reg        softctl;                 // CTRL bit 1: HALT/RUN to firmware
    reg [1:0]  fw_run;                  // STATUS bits 1, 2 from firmware (SOFTCTL)
    reg [7:0]  wr_lo, wr_hi;
    reg        wr_any;                  // since REGW was cleared
    reg        tx_wrote;                // in this transaction
    reg [23:0] xreg;

    assign irq = |(evt & ien);

    // ---------------- Sechs state ----------------
    reg [7:0]  ptr;
    reg [7:0]  addr_new;
    reg        addr_stage, addr_pend;
    reg [4:0]  info_i;
    reg        xfirst;

    wire        halted_s = halt | prog;
    wire [7:0]  fault_v  = hw_fault ? 8'd4 : fw_fault;
    wire        st_halt  = halted_s | (softctl & cpu_running & fw_run[0]);
    wire        st_run   = cpu_running & (!softctl | fw_run[1]);
    wire [7:0]  status_v = {1'b0, fw_stat[2], fault_v != 8'd0, fw_stat[1], fw_stat[0],
                            st_run, st_halt, boot_window};
    wire [7:0]  ok_v     = {3'b000, fw_ok4, !st_halt, !fw_stat[2], fault_v == 8'd0, 1'b1};
    wire        fw_serve = fwregs && cpu_running && !prog;

    // built-in INFO text
    function [7:0] info_ch;
        input [4:0] i;
        case (i)
        5'd0: info_ch = "f";  5'd1: info_ch = "w";  5'd2: info_ch = "=";
        5'd3: info_ch = "n";  5'd4: info_ch = "o";  5'd5: info_ch = "n";
        5'd6: info_ch = "e";  5'd7: info_ch = 8'h0A; 5'd8: info_ch = "m";
        5'd9: info_ch = "o";  5'd10: info_ch = "d"; 5'd11: info_ch = "=";
        5'd12: info_ch = "A"; 5'd13: info_ch = "n"; 5'd14: info_ch = "g";
        5'd15: info_ch = "s"; 5'd16: info_ch = "t"; 5'd17: info_ch = " ";
        5'd18: info_ch = "E"; 5'd19: info_ch = "i"; 5'd20: info_ch = "n";
        5'd21: info_ch = "f"; 5'd22: info_ch = "a"; 5'd23: info_ch = "l";
        5'd24: info_ch = "l"; 5'd25: info_ch = 8'h0A;
        default: info_ch = 8'h00;
        endcase
    endfunction

    // ---------------- loader registers ----------------
    reg [31:0] ladr, lreg, lbuf;
    reg [4:0]  lslot;
    reg        lmode;                   // 1: word mode
    reg        lerr;

    // ---------------- byte handling ----------------
    localparam [3:0] H_IDLE = 4'd0, H_WIN = 4'd1, H_BUS = 4'd2, H_SPI = 4'd3,
                     H_DBG = 4'd4, H_STEP = 4'd5, H_CHECK = 4'd6, H_FW = 4'd7,
                     H_DONE = 4'd8, H_STEP2 = 4'd9, H_DBGW = 4'd10;
    reg [3:0]  h;
    reg        h_rd;                    // current byte is a read
    reg        h_adv;                   // advance the pointer afterwards
    reg [7:0]  h_byte;
    reg        h_step;

    // is ptr a port register (pointer does not advance)?
    wire is_port = ptr == 8'h08 || (ptr == 8'h09 && !fw_serve) ||
                   (prog && (ptr == 8'h86 || ptr == 8'h87));

    // immediate read value of a hardware register
    reg [7:0] hwval;
    always @(*) begin
        hwval = 8'h00;
        case (ptr)
        8'h00: hwval = "S";
        8'h01: hwval = "6";
        8'h02: hwval = 8'h05;
        8'h03: hwval = {1'b1, 2'b00, fw_caps};
        8'h04: hwval = status_v;
        8'h05: hwval = ok_v;
        8'h06: hwval = fault_v;
        8'h09: hwval = info_ch(info_i);
        8'h81: hwval = {awidth, mem_found, img_valid, raw_sel, cpu_halted, lerr, 1'b0};
        8'h82: hwval = ladr[7:0];   8'h83: hwval = ladr[15:8];
        8'h84: hwval = ladr[23:16]; 8'h85: hwval = ladr[31:24];
        8'h88: hwval = lreg[7:0];   8'h89: hwval = lreg[15:8];
        8'h8A: hwval = lreg[23:16]; 8'h8B: hwval = lreg[31:24];
        8'h8C: hwval = {3'b000, lslot};
        8'h8D: hwval = {7'd0, lmode};
        default: hwval = 8'h00;
        endcase
    end

    wire [1:0] lane = ladr[1:0];

    // loader bus and debug requests from the loader registers (stable
    // while a request is pending)
    assign lb_adr    = lmode ? {ladr[31:2], 2'b00} : ladr;
    assign lb_be     = lmode ? 4'hF : 4'b0001 << lane;
    assign lb_wdata  = lmode ? {h_byte, lbuf[23:0]} : {4{h_byte}};
    assign dbg_pc    = lslot == 5'd31;
    assign dbg_slot  = lslot;
    assign dbg_wdata = lreg;

    // one timeout counter: firmware answering a byte (H_FW), or taking a
    // HALT (SOFTCTL); restarted by each new wait
    reg [XTIMEOUT_LOG2:0] to;
    wire to_run = h == H_FW || (evt[6] && !halt);


    // read data: from the current state, taken by the bus with ack
    always @(*) begin
        rdata = 32'd0;
        case (adr)
        6'h00: rdata = {27'd0, fw_caps};
        6'h01: rdata = {24'd0, 1'b0, fw_stat[2], 1'b0, fw_stat[1:0], fw_run, 1'b0};
        6'h02: rdata = {24'd0, fw_fault};
        6'h03: rdata = {27'd0, fw_ok4, 4'd0};
        6'h04: rdata = {30'd0, softctl, fwregs};
        6'h05: rdata = {24'd0, evt};
        6'h06: rdata = {24'd0, ien};
        6'h07: rdata = {16'd0, wr_hi, wr_lo};
        6'h08: rdata = {8'd0, xreg};
        6'h0A: rdata = {25'd0, my_addr};
        default: ;
        endcase
        if (!ack) rdata = 32'd0;    // 0 unless answering: the bus ORs all slaves
    end

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            my_addr <= 7'h0C; fw_caps <= 5'd0; fw_stat <= 3'd0; fw_fault <= 8'd0;
            fw_ok4 <= 1'b0; fwregs <= 1'b0; evt <= 8'd0; ien <= 8'd0;
            softctl <= 1'b0; fw_run <= 2'b00; to <= 0;
            wr_lo <= 8'hFF; wr_hi <= 8'h00; wr_any <= 1'b0; tx_wrote <= 1'b0; xreg <= 24'd0;
            ptr <= 8'd0; addr_new <= 8'd0; addr_stage <= 1'b0; addr_pend <= 1'b0;
            info_i <= 5'd0; xfirst <= 1'b0;
            ladr <= 32'd0; lreg <= 32'd0; lbuf <= 32'd0; lslot <= 5'd0; lmode <= 1'b0;
            lerr <= 1'b0;
            h <= H_IDLE; h_rd <= 1'b0; h_adv <= 1'b0; h_byte <= 8'd0; h_step <= 1'b0;
            halt <= 1'b0; prog <= 1'b0; run_pulse <= 1'b0; reset_pulse <= 1'b0;
            check_req <= 1'b0; addressed <= 1'b0;
            win_req <= 1'b0; win_we <= 1'b0; win_adr <= 7'd0; win_wdata <= 8'd0;
            lb_req <= 1'b0; lb_we <= 1'b0;
            dbg_req <= 1'b0; dbg_we <= 1'b0; dbg_step <= 1'b0;
            raw_sel <= 1'b0; raw_req <= 1'b0; raw_tx <= 8'd0; unlock <= 1'b0;
            wr_done <= 1'b0; rd_done <= 1'b0; rd_byte <= 8'd0;
            ack <= 1'b0;
        end else begin
            wr_done <= 1'b0; rd_done <= 1'b0;
            run_pulse <= 1'b0; reset_pulse <= 1'b0; check_req <= 1'b0;
            addressed <= 1'b0; dbg_req <= 1'b0; dbg_step <= 1'b0; unlock <= 1'b0;
            ack <= 1'b0;
            if (win_ack) win_req <= 1'b0;
            if (lb_ack || lb_err) lb_req <= 1'b0;
            if (raw_ack) raw_req <= 1'b0;
            if (to_run) to <= to + 1'b1;

            if (cfg_load) my_addr <= cfg_addr_ok ? cfg_addr : 7'h0C;

            // transaction start and end
            if (ev_addr) begin
                addressed <= 1'b1;
                info_i <= 5'd0;
                xfirst <= 1'b1;
                addr_stage <= 1'b0;
            end
            if (ev_stop) begin
                evt[5] <= 1'b1;               // STOP
                if (tx_wrote) evt[0] <= 1'b1; // REGW
                tx_wrote <= 1'b0;
                if (addr_pend) begin
                    my_addr <= addr_new[6:0];
                    evt[2] <= 1'b1;           // ADDR: firmware stores it
                    addr_pend <= 1'b0;
                end
            end

            // ---------------- bytes from the I2C engine ----------------
            case (h)
            H_IDLE:
                if (wr_req && !wr_done) begin
                    h_rd <= 1'b0;
                    h_byte <= wr_byte;
                    if (wr_first) begin             // register pointer
                        ptr <= wr_byte;
                        info_i <= 5'd0;
                        h <= H_DONE; h_adv <= 1'b0;
                    end else begin
                        h_adv <= !is_port;
                        h <= H_DONE;
                        if (ptr >= 8'h80 && !prog) begin
                            win_req <= 1'b1; win_we <= 1'b1;
                            win_adr <= ptr[6:0]; win_wdata <= wr_byte;
                            wr_any <= 1'b1;
                            tx_wrote <= 1'b1;
                            if (ptr < wr_lo || !wr_any) wr_lo <= ptr;
                            if (ptr > wr_hi || !wr_any) wr_hi <= ptr;
                            h <= H_WIN;
                        end else if (ptr >= 8'h09 && ptr < 8'h80 && fw_serve) begin
                            xreg <= {wr_byte, 6'd0, xfirst, 1'b0, ptr};
                            xfirst <= 1'b0;
                            evt[1] <= 1'b1;
                            to <= 0;
                            h <= H_FW;
                        end else if (ptr >= 8'h80) begin    // loader, write
                            case (ptr)
                            8'h80: case (wr_byte)
                                8'h01, 8'h02, 8'h03: begin  // REGRD, REGWR, STEP
                                    dbg_we <= wr_byte == 8'h02;
                                    h_step <= wr_byte == 8'h03;
                                    h <= H_DBGW;            // CPU must be stopped
                                end
                                8'h04: begin prog <= 1'b0; halt <= 1'b0; end
                                8'h05: raw_sel <= 1'b1;
                                8'h06: raw_sel <= 1'b0;
                                8'h07: begin check_req <= 1'b1; h <= H_CHECK; end
                                8'h08: lerr <= 1'b0;
                                8'h09: unlock <= 1'b1;
                                default: ;
                                endcase
                            8'h82: ladr[7:0]   <= wr_byte;
                            8'h83: ladr[15:8]  <= wr_byte;
                            8'h84: ladr[23:16] <= wr_byte;
                            8'h85: ladr[31:24] <= wr_byte;
                            8'h86: begin                    // LDATA
                                if (!lmode) begin
                                    lb_req <= 1'b1; lb_we <= 1'b1;
                                    h <= H_BUS;
                                end else begin
                                    lbuf[lane*8 +: 8] <= wr_byte;
                                    if (lane == 2'd3) begin
                                        lb_req <= 1'b1; lb_we <= 1'b1;
                                        h <= H_BUS;
                                    end else
                                        ladr <= ladr + 32'd1;
                                end
                            end
                            8'h87: begin                    // LSPI
                                raw_req <= 1'b1; raw_tx <= wr_byte;
                                h <= H_SPI;
                            end
                            8'h88: lreg[7:0]   <= wr_byte;
                            8'h89: lreg[15:8]  <= wr_byte;
                            8'h8A: lreg[23:16] <= wr_byte;
                            8'h8B: lreg[31:24] <= wr_byte;
                            8'h8C: lslot <= wr_byte[4:0];
                            8'h8D: lmode <= wr_byte[0];
                            default: ;
                            endcase
                        end else case (ptr)                  // core registers
                            8'h07: case (wr_byte)
                                8'h01: if (softctl && cpu_running) begin
                                    evt[6] <= 1'b1; to <= 0;    // firmware stops its program
                                end else halt <= 1'b1;
                                8'h02: if (softctl && cpu_running) evt[7] <= 1'b1;
                                else if (img_valid) begin
                                    halt <= 1'b0; prog <= 1'b0; run_pulse <= 1'b1;
                                end
                                8'h03: reset_pulse <= 1'b1;
                                8'h05: evt[3] <= 1'b1;
                                8'h06: prog <= 1'b1;
                                default: ;
                                endcase
                            8'h08: begin                     // ADDR, then ~ADDR
                                if (!addr_stage) begin
                                    addr_new <= wr_byte;
                                    addr_stage <= 1'b1;
                                end else begin
                                    addr_stage <= 1'b0;
                                    if (wr_byte == ~addr_new && addr_new >= 8'h08 && addr_new <= 8'h77)
                                        addr_pend <= 1'b1;
                                end
                            end
                            default: ;
                        endcase
                    end
                end else if (rd_req && !rd_done) begin
                    h_rd <= 1'b1;
                    h_adv <= !is_port;
                    h_byte <= hwval;
                    h <= H_DONE;
                    if (ptr == 8'h09 && !fw_serve && info_ch(info_i) != 8'h00)
                        info_i <= info_i + 1'b1;
                    if (ptr >= 8'h80 && !prog) begin
                        win_req <= 1'b1; win_we <= 1'b0; win_adr <= ptr[6:0];
                        h <= H_WIN;
                    end else if (ptr >= 8'h09 && ptr < 8'h80 && fw_serve) begin
                        xreg <= {8'd0, 6'd0, xfirst, 1'b1, ptr};
                        xfirst <= 1'b0;
                        evt[1] <= 1'b1;
                        to <= 0;
                        h <= H_FW;
                    end else if (prog && ptr == 8'h86) begin
                        if (!lmode) begin
                            lb_req <= 1'b1; lb_we <= 1'b0;
                            h <= H_BUS;
                        end else if (lane == 2'd0) begin
                            lb_req <= 1'b1; lb_we <= 1'b0;
                            h <= H_BUS;
                        end else begin
                            h_byte <= lbuf[lane*8 +: 8];
                            ladr <= ladr + 32'd1;
                        end
                    end else if (prog && ptr == 8'h87) begin
                        raw_req <= 1'b1; raw_tx <= 8'h00;
                        h <= H_SPI;
                    end
                end
            H_WIN:
                if (win_ack) begin
                    if (h_rd) h_byte <= win_rdata;
                    h <= H_DONE;
                end
            H_BUS:
                if (lb_ack || lb_err) begin
                    if (lb_err) lerr <= 1'b1;
                    if (h_rd) begin
                        if (lmode) begin
                            lbuf <= lb_err ? 32'd0 : lb_rdata;
                            h_byte <= lb_err ? 8'd0 : lb_rdata[7:0];
                        end else
                            h_byte <= lb_err ? 8'd0 : lb_rdata[lane*8 +: 8];
                    end
                    ladr <= ladr + 32'd1;
                    h <= H_DONE;
                end
            H_SPI:
                if (raw_ack) begin
                    if (h_rd) h_byte <= raw_rx;
                    h <= H_DONE;
                end
            H_DBG:
                if (dbg_ack) begin
                    if (!dbg_we) lreg <= dbg_rdata;
                    h <= H_DONE;
                end
            H_DBGW:
                if (cpu_halted) begin
                    if (h_step) begin dbg_step <= 1'b1; h <= H_STEP; end
                    else begin dbg_req <= 1'b1; h <= H_DBG; end
                end
            H_STEP: h <= H_STEP2;                   // let the step start
            H_STEP2:
                if (cpu_halted) h <= H_DONE;
            H_CHECK:
                if (!check_req && !boot_busy) h <= H_DONE;
            H_FW: begin                             // firmware answers (XACK)
                if (to[XTIMEOUT_LOG2]) begin
                    evt[4] <= 1'b1;
                    evt[1] <= 1'b0;
                    h_byte <= 8'd0;
                    h <= H_DONE;
                end
            end
            H_DONE: begin
                if (h_rd) begin rd_byte <= h_byte; rd_done <= 1'b1; end
                else wr_done <= 1'b1;
                if (h_adv) ptr <= ptr + 1'b1;
                h <= H_IDLE;
            end
            default: h <= H_IDLE;
            endcase

            // ---------------- firmware-side registers ----------------
            if (req && !ack) begin
                ack <= 1'b1;
                
                case (adr)
                6'h00: begin if (we) fw_caps <= wdata[4:0]; end
                6'h01: begin
                    
                    if (we) begin fw_stat <= {wdata[6], wdata[4], wdata[3]}; fw_run <= wdata[2:1]; end
                end
                6'h02: begin if (we) fw_fault <= wdata[7:0]; end
                6'h03: begin if (we) fw_ok4 <= wdata[4]; end
                6'h04: begin
                    
                    if (we) begin fwregs <= wdata[0]; softctl <= wdata[1]; end
                end
                6'h05: begin if (we) evt <= evt & ~wdata[7:0]; end
                6'h06: begin if (we) ien <= wdata[7:0]; end
                6'h07: begin
                    
                    if (!we) ;                      // read only
                end
                6'h09: if (we && h == H_FW) begin   // XACK
                    h_byte <= wdata[7:0];
                    if (wdata[8]) h_adv <= 1'b0;
                    evt[1] <= 1'b0;
                    h <= H_DONE;
                end
                6'h0A: begin if (we) my_addr <= wdata[6:0]; end
                default: ;
                endcase
            end
            // WRANGE restarts when REGW is cleared
            if (req && !ack && we && adr == 6'h05 && wdata[0]) wr_any <= 1'b0;
            // SOFTCTL: a HALT the firmware does not take within the
            // timeout holds the CPU, so a module can always be halted
            if (evt[6] && !halt) begin
                if (to[XTIMEOUT_LOG2]) halt <= 1'b1;
            end
            if (restart) begin
                fwregs <= 1'b0; evt <= 8'd0; ien <= 8'd0; ack <= 1'b0;
                softctl <= 1'b0; fw_run <= 2'b00;
                fw_caps <= 5'd0; fw_stat <= 3'd0; fw_fault <= 8'd0; fw_ok4 <= 1'b0;
            end
        end
endmodule

`default_nettype wire
