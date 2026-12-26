// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Carry-chain test: 24-bit counter, the chain spans four logic tiles.
module count24 (input clk, input en, output [23:0] q);
	reg [23:0] c = 24'd0;
	always @(posedge clk)
		if (en) c <= c + 24'd1;
	assign q = c;
endmodule
