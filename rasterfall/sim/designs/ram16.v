// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// RAM block test for the formal check: 16 words (the unused words of the
// block fold away), initial contents, read and write, byte lanes 0-3.
module ram16 (input clk, input we, input [3:0] addr, input [7:0] din, output reg [7:0] dout);
	reg [7:0] mem [0:15];
	integer i;
	initial
		for (i = 0; i < 16; i = i + 1)
			mem[i] = (i * 73 + 5) & 8'hFF;
	always @(posedge clk)
		if (we) mem[addr] <= din;
		else dout <= mem[addr];
endmodule
