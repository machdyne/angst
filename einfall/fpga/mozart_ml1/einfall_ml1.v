// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Angst Einfall gateware for the Machdyne Mozart ML1 (ECP5 LFE5U-45F).
// Two module revisions (pins from machdyne/sechzig, as in rasterfall/):
//   ML1 v2 (mozart_ml1.lpf):   UART B4/C4, LED P1, microSD socket pins
//   ML1 v1 (mozart_ml1v1.lpf): UART B3/A2, no LED; build with -DEF_ML1V1:
//                              no Sechs pins (A/B released, unconnected)
//
//   clock      48 MHz oscillator / 2 = 24 MHz (the nominal RO clock)
//   SPI memory an SPI F-RAM emulated in block RAM (einfall_spimem, 32 KB),
//              preloaded with the image given at build time; contents are
//              lost at power-off
//   C, D       UART0 RX / TX: the carrier's RP2040 bridges them to USB
//              serial (console: Machdyne BASIC, autobaud)
//   A, B       Sechs I2C on the microSD socket's SCK / MOSI pins (open
//              drain, pulled up), for an external master on an SD breakout
//   LED_B      on while the SPI memory is selected: dark when Einfall sleeps
//   reset      power-on, held for 2^16 clocks
//   PROGRAMN   M8 released (open drain), as machboot and Zeitlos do
//
// Zufall is left out of this build (its ring oscillators need an ECP5
// placement of their own).

`timescale 1ns/1ps
`default_nettype none

module einfall_ml1 #(
    parameter W    = 1,
    parameter INIT = "image.hex",
    parameter BOOTWIN_LOG2 = 24         // 2^24 clocks: 0.7 s at 24 MHz
) (
    input  wire CLK_48,
    input  wire UART0_RX,
    output wire UART0_TX,
`ifndef EF_ML1V1
    output wire LED_B,
    inout  wire SD_SCK,                 // Sechs A (SCL)
    inout  wire SD_MOSI,                // Sechs B (SDA)
`endif
    output wire PROGRAMN                // M8: SYS_RST_N, watched by the carrier's RP2040
);
    // M8 is wired to PROGRAMN (and the carrier's SYS_RST_N): it must be
    // released, or an unused pin's default pull-down holds the FPGA in
    // configuration. Open drain (LPF): 1 = released.
    assign PROGRAMN = 1'b1;

    // 24 MHz
    reg clk = 1'b0;
    always @(posedge CLK_48) clk <= ~clk;

    // power-on reset
    reg [16:0] por = 17'd0;
    always @(posedge clk) if (!por[16]) por <= por + 1'b1;
    wire rst_n = por[16];

    wire scl_oe, sda_oe;
    wire mcs_n, msck, mosi, miso;
    wire [1:0] cd_oe, cd_o, cd_pu, cd_pd;

`ifndef EF_ML1V1
    assign SD_SCK  = scl_oe ? 1'b0 : 1'bz;
    assign SD_MOSI = sda_oe ? 1'b0 : 1'bz;
    assign LED_B    = !mcs_n;
    wire scl_i = SD_SCK, sda_i = SD_MOSI;
`else
    wire scl_i = 1'b1, sda_i = 1'b1;   // no Sechs bus on this board
`endif
    assign UART0_TX = cd_oe[1] ? cd_o[1] : 1'b1;

    einfall_soc #(.W(W), .ZUFALL(0), .BOOTWIN_LOG2(BOOTWIN_LOG2)) u_soc (
        .clk(clk), .rst_n(rst_n),
        .scl_i(scl_i), .sda_i(sda_i), .scl_oe(scl_oe), .sda_oe(sda_oe),
        .mcs_n(mcs_n), .msck(msck), .mosi(mosi), .miso(miso),
        .cd_oe(cd_oe), .cd_o(cd_o), .cd_pu(cd_pu), .cd_pd(cd_pd),
        .cd_i({1'b1, UART0_RX}),
        .zro1(1'b0), .zro2(1'b0)
    );

    einfall_spimem #(.ABITS(15), .INIT(INIT)) u_mem (
        .clk(clk), .cs_n(mcs_n), .sck(msck), .si(mosi), .so(miso)
    );
endmodule

`default_nettype wire
