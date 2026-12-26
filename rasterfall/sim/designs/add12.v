// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Carry-chain test: a 12-bit add, so the chain crosses from one logic tile
// into the tile above (proven for every input value).
module add12 (input [11:0] a, output [12:0] y);
	assign y = a + 12'd2779;
endmodule
