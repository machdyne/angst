// 8-bit counter with enable and synchronous reset; bit 7 also inverted.
module counter (input clk, input en, input rst, output [7:0] q, output nq7);
	reg [7:0] c = 8'd0;
	always @(posedge clk)
		if (rst) c <= 8'd0;
		else if (en) c <= c + 8'd1;
	assign q = c;
	assign nq7 = ~c[7];
endmodule
