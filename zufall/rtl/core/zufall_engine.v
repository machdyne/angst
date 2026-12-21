// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_engine: the Zufall TRNG with a parallel register port instead of
// the I2C slave. Used by zufall_core (stand-alone device: engine + I2C)
// and by chips that integrate Zufall as IP and reach its registers over an
// internal bus. Function, register map, health tests and output policy
// are those of zufall_core; see the description there.
//
// Register port: a write takes effect on the clock edge where reg_wr is 1
// (address reg_waddr, data reg_wdata). reg_rdata follows reg_raddr
// combinationally; reading has no side effects.

`timescale 1ns/1ps
`default_nettype none

module zufall_engine #(
    parameter [3:0] REV      = 4'h0,    // VERSION[7:4]: 0 gateware, 1.. silicon
    // eRO
    parameter DIV_BITS   = 12,      // sampling every 2^DIV_BITS RO2 periods
    parameter LOW_BITS   = 6,       // LOW mode: every 2^LOW_BITS RO2 periods
    parameter TB_BIT     = 9,       // clock-loss timebase f_ro2 / 2^(TB_BIT+1)
    parameter PRESCALE   = 7,       // RO -> freqmon divider 2^PRESCALE
    // health tests (tools/cutoffs.py; defaults H=0.5, alpha=2^-40)
    parameter RCT_CUTOFF = 81,
    parameter LAG_MAX    = 9,
    parameter ROT_LOG2   = 8,
    parameter APT_LOG2W  = 10,
    parameter APT_CUTOFF = 824,
    // frequency monitor
    // default window = 2^WIN_BITS system clocks (CONFIG.FWIN scales it);
    // counts = f_ro / 2^PRESCALE * window / f_sys
    // (defaults for a 50 MHz system clock: RO1 ~100 MHz -> ~128, RO2 ~70 MHz -> ~90;
    //  the bounds MUST be set from characterization)
    parameter WIN_BITS   = 13,
    parameter FCW        = 8,
    parameter FMIN1      = 16,
    parameter FMAX1      = 250,
    parameter FMIN2      = 16,
    parameter FMAX2      = 250
) (
    input  wire clk,          // system clock, 0.65..75 MHz (FPGA); range in CONFIG.FWIN
    input  wire arst_n,       // asynchronous reset (POR)
    input  wire ro1,
    input  wire ro2,
    // register port (system clock domain): a write takes effect on the
    // clock edge where reg_wr is 1; reg_rdata follows reg_raddr
    input  wire       reg_wr,
    input  wire [2:0] reg_waddr,
    input  wire [7:0] reg_wdata,
    input  wire [2:0] reg_raddr,
    output reg  [7:0] reg_rdata,
    output wire       htick,      // START/STOP timebase for an I2C slave
    output wire       srst_n,     // synchronized reset of the clk domain, for
                                  // logic on the register port
    // data interface
    output reg  out_bit,      // OUT
    output reg  out_tgl,      // STROBE
    output wire fault,        // FAULT (active high)
    // characterization only (prescaled oscillators); leave open in production
    output wire p1,
    output wire p2
);
    localparam [7:0] ID      = 8'h41;
    localparam [7:0] VERSION = {REV, 4'h7};

    // ---------------- resets per clock domain ----------------
    wire rst_n, rst1_n, rst2_n;
    zufall_rst_sync u_rs  (.clk(clk), .arst_n(arst_n), .rst_n(rst_n));
    assign srst_n = rst_n;
    zufall_rst_sync u_rs1 (.clk(ro1), .arst_n(arst_n), .rst_n(rst1_n));
    zufall_rst_sync u_rs2 (.clk(ro2), .arst_n(arst_n), .rst_n(rst2_n));

    // ---------------- registers written through the register port ----------------
    wire       wr    = reg_wr;
    wire [2:0] waddr = reg_waddr;
    wire [7:0] wdata = reg_wdata;
    reg  [1:0] div;
    reg  [1:0] fwin;
    reg        low;
    wire       do_clear = wr && waddr == 3'd3 && wdata == 8'h01;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            div   <= 2'd0;
            fwin  <= 2'd0;
            low   <= 1'b0;
        end else if (wr && waddr == 3'd4) begin
            fwin  <= wdata[5:4];
            div   <= wdata[3:2];
            low   <= wdata[0];
        end

    // LOW (jitter measurement): output is never production grade
    wire test_mode = low;

    // ---------------- oscillator domains ----------------
    wire ero_bit, ero_tgl;

    wire tb2;
    zufall_ero #(.DIV_BITS(DIV_BITS), .LOW_BITS(LOW_BITS), .PRE_BIT(PRESCALE-1), .TB_BIT(TB_BIT)) u_ero (
        .ro2(ro2), .rst_n(rst2_n), .ro1(ro1), .low_sel(low),
        .bit_o(ero_bit), .tgl_o(ero_tgl), .pre_o(p2), .tb_o(tb2)
    );
    zufall_prescale #(.BITS(PRESCALE)) u_pre1 (.clk(ro1), .rst_n(rst1_n), .q(p1));

    // ---------------- eRO bits into the system clock domain ----------------
    wire tgl_s;
    reg  tgl_d;
    zufall_sync u_sync (.clk(clk), .rst_n(rst_n), .d(ero_tgl), .q(tgl_s));
    // ero_bit is held for >= 2^(DIV_BITS-3) RO2 periods after its toggle, so it
    // is stable whenever the toggle is seen here (no synchronizer needed)
    wire ero_valid = tgl_s ^ tgl_d;
    wire raw_bit   = ero_bit;

    // CONFIG.DIV: use only every 2^DIV-th sample (longer accumulation)
    // (registered: raw_valid is a single flop output, one cycle after the
    // toggle; ero_bit is still held)
    reg [2:0] dcnt;
    reg       raw_valid;
    wire      take = (div == 2'd0) | (div == 2'd1 & dcnt[0]) |
                     (div == 2'd2 & &dcnt[1:0]) | (div == 2'd3 & &dcnt);

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            tgl_d     <= 1'b0;
            dcnt      <= 3'd0;
            raw_valid <= 1'b0;
        end else begin
            tgl_d     <= tgl_s;
            raw_valid <= ero_valid & take;
            if (ero_valid) dcnt <= dcnt + 1'b1;
        end

    // ---------------- monitor reset ----------------
    // CLEAR resets the health tests and the frequency monitor for one cycle,
    // discarding every window and run that may contain earlier samples.
    // mon_rst_n comes from a flop.
    reg mon_rst_n;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) mon_rst_n <= 1'b0;
        else        mon_rst_n <= ~do_clear;

    // ---------------- health tests ----------------
    wire fail_rct, fail_per, fail_apt, apt_window, hit_now;
    zufall_health #(
        .RCT_CUTOFF(RCT_CUTOFF), .LAG_MAX(LAG_MAX), .ROT_LOG2(ROT_LOG2),
        .APT_LOG2W(APT_LOG2W), .APT_CUTOFF(APT_CUTOFF)
    ) u_health (
        .clk(clk), .rst_n(mon_rst_n), .bit_i(raw_bit), .valid_i(raw_valid),
        .fail_rct(fail_rct), .fail_per(fail_per), .fail_apt(fail_apt),
        .window_done(apt_window), .hit(hit_now)
    );

    wire fbad, fdone1, fdone2;
    zufall_freqmon #(
        .WIN_BITS(WIN_BITS), .CW(FCW),
        .FMIN1(FMIN1), .FMAX1(FMAX1), .FMIN2(FMIN2), .FMAX2(FMAX2)
    ) u_freq (
        .clk(clk), .rst_n(mon_rst_n), .p1(p1), .p2(p2), .fwin(fwin),
        .bad(fbad), .done1(fdone1), .done2(fdone2), .htick(htick)
    );

    // ---------------- system clock loss ----------------
    reg  alive, clr_tgl;
    wire clk_lost;                       // RO2 domain, sticky until CLEAR
    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            alive   <= 1'b0;
            clr_tgl <= 1'b0;
        end else begin
            alive <= ~alive;
            if (do_clear) clr_tgl <= ~clr_tgl;
        end

    zufall_clkmon u_clkmon (
        .ro2(ro2), .rst_n(rst2_n), .tb(tb2), .alive(alive), .clr(clr_tgl), .lost(clk_lost)
    );

    // seen in the system clock domain once the clock runs again
    wire lost_s;
    reg  lost_d;
    zufall_sync u_sync_lost (.clk(clk), .rst_n(rst_n), .d(clk_lost), .q(lost_s));
    always @(posedge clk or negedge rst_n)
        if (!rst_n) lost_d <= 1'b0;
        else        lost_d <= lost_s;
    wire clk_fault = lost_s & ~lost_d;

    // ---------------- startup, sticky alarm ----------------
    // A clear restarts the health tests and the frequency monitor, so every
    // window counted here lies entirely after reset / clear (SP 800-90B
    // startup testing over >= 1024 fresh samples).
    reg c_rep, c_apt, c_freq;
    reg ready, seen_apt, seen_f1, seen_f2;
    wire alarm = c_rep | c_apt | c_freq;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            c_rep <= 1'b0; c_apt <= 1'b0; c_freq <= 1'b0;
            ready <= 1'b0; seen_apt <= 1'b0; seen_f1 <= 1'b0; seen_f2 <= 1'b0;
        end else if (do_clear) begin
            c_rep <= 1'b0; c_apt <= 1'b0; c_freq <= 1'b0;
            ready <= 1'b0; seen_apt <= 1'b0; seen_f1 <= 1'b0; seen_f2 <= 1'b0;
        end else begin
            if (fail_rct || fail_per) c_rep  <= 1'b1;
            if (fail_apt)             c_apt  <= 1'b1;
            if (fbad || clk_fault)    c_freq <= 1'b1;
            if (apt_window) seen_apt <= 1'b1;
            if (fdone1)     seen_f1  <= 1'b1;
            if (fdone2)     seen_f2  <= 1'b1;
            if (seen_apt && seen_f1 && seen_f2 && !alarm) ready <= 1'b1;
        end

    wire out_en = ready & ~alarm;

    // The alarm latches two cycles after the failing sample. Withhold that
    // sample, and drop HEALTHY, from the cycle in which it is tested.
    wire out_ok = out_en & ~hit_now & ~(fail_rct | fail_per | fail_apt);

    // registered, so the pin never glitches; the clock-loss detector acts on
    // the pin directly because it must work while this flop is frozen
    reg healthy;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) healthy <= 1'b0;
        else        healthy <= out_ok & ~test_mode & ~clk_fault;

    assign fault = ~healthy | clk_lost;

    // ---------------- output stream ----------------
    // OUT is presented one cycle before STROBE changes, so a host sampling on
    // the STROBE edge never sees the previous bit.
    reg pend;

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            out_bit <= 1'b0;
            out_tgl <= 1'b0;
            pend    <= 1'b0;
        end else begin
            pend <= 1'b0;
            if (raw_valid && (out_ok || test_mode)) begin
                out_bit <= raw_bit;
                pend    <= 1'b1;
            end
            if (pend) out_tgl <= ~out_tgl;
        end

    wire [7:0] status = {~fault, ready, alarm, c_freq, c_apt, c_rep, 1'b0, 1'b1};

    always @(*) begin
        case (reg_raddr)
            3'd0: reg_rdata = ID;
            3'd1: reg_rdata = VERSION;
            3'd2: reg_rdata = status;
            3'd4: reg_rdata = {2'b00, fwin, div, 1'b0, low};
            default: reg_rdata = 8'd0;
        endcase
    end
endmodule

`default_nettype wire
