// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Carry-chain test: add with a carry-in signal (injection cell), subtract
// (inverted operand), compare (carry-out used by logic).
module addsub (input [6:0] a, input [6:0] b, input cin,
	output [7:0] s, output [6:0] d, output lt);
	assign s = a + b + cin;
	assign d = a - b;
	assign lt = a < b;
endmodule
