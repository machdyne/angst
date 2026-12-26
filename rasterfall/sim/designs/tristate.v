// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Tri-state test: an open-drain line (I2C style), a 2-bit bus with a
// routed output enable, and logic reading the pins back.
module tristate (input clk, input drive_low, input [1:0] sel, input [1:0] d,
	inout sda, inout [1:0] bus, output seen, output [1:0] busin, output reg q);
	assign sda = drive_low ? 1'b0 : 1'bz;
	assign bus = sel[0] ? (sel[1] ? d : ~d) : 2'bzz;
	assign seen = sda;
	assign busin = bus;
	always @(posedge clk)
		q <= sda ^ bus[1];
endmodule
