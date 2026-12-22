// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Angst Rasterfall emulation build A (ECP5): a configurable fabric loaded
// over UART. Board independent; pins come from the board's .lpf.
// Defines: RF_FABRIC (generated fabric module), RF_NIO, RF_GCLK0 (I/O
// number of the GCLK0 pin).
// The GCLK0 pin of the fabric is driven by the board clock divided by
// 2^DIV instead of the external pin, so that designs can run without a
// clock wire. User I/O 0..NPIN-1 go to board pins (io); the others read 1
// (as if pulled up). With RF_NOPINS there is no io port at all.
// The board LEDs show the fabric outputs IO1, IO2, ... (LED_INV for
// active-low LEDs), so a design's outputs are visible without wiring.
// While the fabric is disabled the LEDs blink together (heartbeat).

`default_nettype none

module rasterfall_emu_top #(
	parameter CLK_HZ = 12000000,
	parameter BAUD = 115200,
	parameter DIV = 16,
	parameter NPIN = `RF_NIO,
	parameter NLED = 1,
	parameter LED_INV = 0
) (
	input wire clk,
	input wire uart_rx,
	output wire uart_tx
`ifndef RF_NOLED
	, output wire [NLED-1:0] led
`endif
`ifndef RF_NOPINS
	, inout wire [NPIN-1:0] io
`endif
`ifdef RF_PROGRAMN
	// Mozart/Sergei ML1/ML2: ball M8 is SYS_RST_N, the module reset that the
	// carrier's RP2040 watches (Zeitlos calls it PROGRAMN): open drain in the
	// .lpf, always released here; left unused it could be pulled low
	, output wire programn
`endif
);
`ifdef RF_PROGRAMN
	assign programn = 1'b1;
`endif
	reg [7:0] por = 8'd0;
	always @(posedge clk) if (!por[7]) por <= por + 1'b1;
	wire rst_n = por[7];

	reg [24:0] hb = 0;
	always @(posedge clk) hb <= hb + 1'b1;
	reg [DIV-1:0] div = 0;
	always @(posedge clk) div <= div + 1'b1;
	wire uclk = div[DIV-1];

	wire [15:0] addr; wire we, re, ready, rvalid; wire [31:0] wdata, rdata;
	wire [`RF_NIO-1:0] pin, pout, poe, ppu, pst;
	rasterfall_uart #(.CLKS_PER_BIT(CLK_HZ / BAUD), .BEACON_CLKS(CLK_HZ)) bridge (
		.clk(clk), .rst_n(rst_n), .rx(uart_rx), .tx(uart_tx),
		.cfg_addr(addr), .cfg_we(we), .cfg_wdata(wdata), .cfg_re(re),
		.cfg_ready(ready), .cfg_rvalid(rvalid), .cfg_rdata(rdata),
		.pads({{(32 - `RF_NIO){1'b0}}, pout & poe}));

	genvar k;
	generate for (k = 0; k < `RF_NIO; k = k + 1) begin : g_io
`ifdef RF_NOPINS
		// no board pins: every user I/O reads 1, as if pulled up
		if (k == `RF_GCLK0) begin : g_clk
			assign pin[k] = uclk;
		end else begin : g_one
			assign pin[k] = 1'b1;
		end
`else
		if (k < NPIN) begin : g_out
			assign io[k] = poe[k] ? pout[k] : 1'bz;
		end
		if (k == `RF_GCLK0) begin : g_clk
			assign pin[k] = uclk;
		end else if (k < NPIN) begin : g_in
			assign pin[k] = io[k];
		end else begin : g_one
			assign pin[k] = 1'b1;     // unconnected: reads 1, as if pulled up
		end
`endif
	end endgenerate
`ifdef RF_NOLED
	wire [NLED-1:0] led;
`endif
	generate for (k = 0; k < NLED; k = k + 1) begin : g_led
		// fabric off: heartbeat (~1.4 Hz at 48 MHz) shows the gateware runs
		assign led[k] = (led_enabled ? (poe[k + 1] & pout[k + 1]) : hb[24]) ^ LED_INV[0];
	end endgenerate
	wire led_enabled;

	`RF_FABRIC fabric (
		.cfg_clk(clk), .cfg_rst_n(rst_n), .cfg_addr(addr), .cfg_we(we),
		.cfg_wdata(wdata), .cfg_re(re), .cfg_ready(ready), .cfg_rvalid(rvalid),
		.cfg_rdata(rdata), .clk_int(clk), .pad_in(pin), .pad_out(pout),
		.pad_oe(poe), .pad_pu(ppu), .pad_st(pst), .enabled(led_enabled));
endmodule

`default_nettype wire
