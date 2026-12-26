// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// RAM block test: 512 x 8 with initial contents, read and write.
module ramtest (input clk, input we, input [8:0] addr, input [7:0] din, output reg [7:0] dout);
	reg [7:0] mem [0:511];
	integer i;
	initial begin
		dout = 8'd0;
		for (i = 0; i < 512; i = i + 1)
			mem[i] = (i * 37 + (i >> 4)) & 8'hFF;
	end
	always @(posedge clk)
		if (we) mem[addr] <= din;
		else dout <= mem[addr];
endmodule
