// Combinational: 4-bit add, compare, parity and a mux.
module comb (input [3:0] a, input [3:0] b, input s, output [4:0] sum, output eq, output lt, output par, output m);
	assign sum = a + b;
	assign eq = a == b;
	assign lt = a < b;
	assign par = ^{a, b};
	assign m = s ? a[0] & b[3] : a[2] | b[1];
endmodule
