// 16-bit Galois LFSR with asynchronous reset to a non-zero seed, a
// negative-edge register and a clock-enabled shift register.
module lfsr (input clk, input arst, input ce, input din, output [3:0] q, output neg, output [3:0] sh);
	reg [15:0] r = 16'hACE1;
	always @(posedge clk or posedge arst)
		if (arst) r <= 16'hACE1;
		else r <= {1'b0, r[15:1]} ^ (r[0] ? 16'hB400 : 16'h0000);
	assign q = r[3:0];
	reg n = 1'b0;
	always @(negedge clk) n <= r[5] ^ din;
	assign neg = n;
	reg [3:0] s = 4'd0;
	always @(posedge clk) if (ce) s <= {s[2:0], din};
	assign sh = s;
endmodule
