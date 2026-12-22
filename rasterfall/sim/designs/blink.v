// Hardware smoke test: 4-bit counter with enable (LEDs).
module blink (input clk, input en, output [3:0] q);
	reg [3:0] c = 4'd0;
	always @(posedge clk) if (en) c <= c + 4'd1;
	assign q = c;
endmodule
