// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// zufall_core: technology-independent Zufall TRNG core.
//
// One configuration for the ASIC and the iCE40 gateware: the ASIC contains
// exactly what has been tested in the FPGA.
//
// zufall_engine (everything except the I2C slave) plus zufall_i2c.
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
// Control interface: I2C slave at I2C_ADDR. I2C is only needed for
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
    output wire out_bit,      // OUT
    output wire out_tgl,      // STROBE
    output wire fault,        // FAULT (active high)
    // characterization only (prescaled oscillators); leave open in production
    output wire p1,
    output wire p2
);
    wire       wr;
    wire [2:0] waddr, raddr;
    wire [7:0] wdata, rdata;
    wire       htick, rst_n;

    zufall_engine #(
        .REV(REV), .DIV_BITS(DIV_BITS), .LOW_BITS(LOW_BITS), .TB_BIT(TB_BIT),
        .PRESCALE(PRESCALE), .RCT_CUTOFF(RCT_CUTOFF), .LAG_MAX(LAG_MAX),
        .ROT_LOG2(ROT_LOG2), .APT_LOG2W(APT_LOG2W), .APT_CUTOFF(APT_CUTOFF),
        .WIN_BITS(WIN_BITS), .FCW(FCW), .FMIN1(FMIN1), .FMAX1(FMAX1),
        .FMIN2(FMIN2), .FMAX2(FMAX2)
    ) u_engine (
        .clk(clk), .arst_n(arst_n), .ro1(ro1), .ro2(ro2),
        .reg_wr(wr), .reg_waddr(waddr), .reg_wdata(wdata),
        .reg_raddr(raddr), .reg_rdata(rdata), .htick(htick), .srst_n(rst_n),
        .out_bit(out_bit), .out_tgl(out_tgl), .fault(fault), .p1(p1), .p2(p2)
    );

    // I2C slave, on the engine's system clock domain reset
    zufall_i2c #(.ADDR(I2C_ADDR), .AW(3), .HOLD(I2C_HOLD)) u_i2c (
        .clk(clk), .rst_n(rst_n), .scl(scl), .sda(sda_i), .sda_oe(sda_oe),
        .wr(wr), .waddr(waddr), .wdata(wdata), .raddr(raddr), .rdata(rdata), .htick(htick)
    );
endmodule

`default_nettype wire
