// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_core: technology-independent Zufall TRNG core.
//
// One configuration for the ASIC and the iCE40 gateware: the ASIC contains
// exactly what has been tested in the FPGA.
//
// Contains everything except the ring oscillators themselves, the power-on
// reset and the pads. The two oscillators are passed in as clocks/signals,
// together with an asynchronous reset and the system clock.
//
//   ro1 --+-------------------------> zufall_ero (data) --> raw bit --+
//         +-> zufall_prescale -> p1 -> zufall_freqmon                  |
//   ro2 --+-> zufall_ero (clock, divider = RO2 prescaler -> p2)       v
//         +-> zufall_clkmon (system clock loss)       zufall_health (system clock)
//                                          |
//                      startup / sticky alarm / output gate
//                                          |
//                          OUT, STROBE, FAULT         zufall_i2c <-> registers
//
// Data interface: every released raw bit is placed on OUT; one system clock
// later STROBE changes state. OUT then holds until the next bit (at least
// 64 RO2 periods, in LOW mode). The host samples OUT on any STROBE edge
// (pin-change interrupt, PIO, polling) together with FAULT.
//
// FAULT (push-pull, active high) is low only while bits may be used. The host
// side has a pull-up (external or the MCU's internal one), so a missing,
// unpowered or unconfigured device reads as FAULT. A clock-loss detector in
// the RO2 domain forces FAULT high if the system clock stops.
//
// Control interface: I2C target at I2C_ADDR. I2C is only needed for
// diagnostics, CLEAR and configuration; the data path works without it.
//
//   reg  name      access  content
//   0x0  ID        R       0x41 ('A')
//   0x1  VERSION   R       {REV, 4'h7}: REV = 0 gateware, 1.. silicon revisions;
//                          low nibble = register map 7
//   0x2  STATUS    R       7 HEALTHY 6 READY 5 ALARM 4 C_FREQ 3 C_APT 2 C_REP
//                          1 reserved (0) 0 reserved (1); normal operation 0xC1
//   0x3  COMMAND   W       0x01 = CLEAR (other values ignored); reads 0x00
//   0x4  CONFIG    R/W     reset 0x00; write, then CLEAR
//                          5:4 FWIN  system-clock range: 0 >= 42 MHz,
//                                    1 10.5-42 MHz, 2 2.6-10.5 MHz,
//                                    3 0.65-2.6 MHz. Sets the frequency-
//                                    monitor window (8192 >> 2*FWIN clocks).
//                          3:2 DIV   N = 4096 << DIV RO2 periods per bit
//                                    (only every 2^DIV-th sample is used)
//                          0   LOW   jitter-measurement mode: sample every
//                                    64 << DIV RO2 periods; FAULT held high,
//                                    raw samples output even during alarms.
//                                    Needs f_clk >= 8 MHz (LP384). Takes
//                                    effect at once; CLEAR after leaving it.
//                          7:6, 1 reserved (0)
//
// Every setting fails safe: a wrong FWIN gives C_FREQ, a larger DIV only
// lowers the bit rate, LOW holds FAULT high. N never goes below 4096 while
// FAULT is low.
//
// Output policy (fail-safe):
//   * bits are released only after the startup tests have passed and while
//     no alarm is latched (LOW mode: always, with FAULT held high)
//   * FAULT is low only in that state; the host side pulls it high
//   * alarms are sticky until CLEAR, which restarts the startup tests
//   * CLEAR resets alarms, health tests, frequency monitor and clock-loss
//     latch: a functional reset without a power cycle (CONFIG is kept)
//
// Output is RAW eRO bits. No conditioning is done here, by design.

`timescale 1ns/1ps
`default_nettype none

module zufall_core #(
    parameter [6:0] I2C_ADDR = 7'h15,
    parameter [3:0] REV      = 4'h0,    // VERSION[7:4]: 0 gateware, 1.. silicon
    parameter       I2C_HOLD = 1,       // SDA hold after SCL falls (0: LP384
                                        // characterization build only, space)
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
    // I2C (pad side)
    input  wire scl,
    input  wire sda_i,
    output wire sda_oe,       // 1 = drive SDA low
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
    zufall_rst_sync u_rs1 (.clk(ro1), .arst_n(arst_n), .rst_n(rst1_n));
    zufall_rst_sync u_rs2 (.clk(ro2), .arst_n(arst_n), .rst_n(rst2_n));

    // ---------------- registers written over I2C ----------------
    wire       wr;
    wire [2:0] waddr, raddr;
    wire [7:0] wdata;
    reg  [7:0] rdata;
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

    wire fbad, fdone1, fdone2, htick;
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

    // ---------------- I2C ----------------
    zufall_i2c #(.ADDR(I2C_ADDR), .AW(3), .HOLD(I2C_HOLD)) u_i2c (
        .clk(clk), .rst_n(rst_n), .scl(scl), .sda(sda_i), .sda_oe(sda_oe),
        .wr(wr), .waddr(waddr), .wdata(wdata), .raddr(raddr), .rdata(rdata), .htick(htick)
    );

    wire [7:0] status = {~fault, ready, alarm, c_freq, c_apt, c_rep, 1'b0, 1'b1};

    always @(*) begin
        case (raddr)
            3'd0: rdata = ID;
            3'd1: rdata = VERSION;
            3'd2: rdata = status;
            3'd4: rdata = {2'b00, fwin, div, 1'b0, low};
            default: rdata = 8'd0;
        endcase
    end
endmodule

`default_nettype wire
