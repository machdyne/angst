// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Rasterfall user primitives (simulation models and Yosys black boxes).

module RF_LUT4 #(parameter [15:0] INIT = 16'h0000) (input I0, I1, I2, I3, output O);
	assign O = INIT[{I3, I2, I1, I0}];
endmodule

// Carry logic of a logic cell: CO = MAJ(I1, I2, CI). Placed together with
// the cell's LUT (same I1/I2 nets, I3 = CI); chains run cell 0..7 and on
// into the tile above.
module RF_CARRY (input I1, I2, CI, output CO);
	assign CO = (I1 & I2) | (I1 & CI) | (I2 & CI);
endmodule

// SR wins over CE (synchronous) or acts at once (asynchronous). The start
// value is SR_VALUE.
module RF_FF #(parameter CLK_INV = 0, HAS_SR = 0, SR_ASYNC = 0, SR_VALUE = 0)
	(input D, CLK, CE, SR, output reg Q);
	wire c = CLK ^ CLK_INV[0];
	wire ar = HAS_SR && SR_ASYNC && SR;
	initial Q = SR_VALUE;
	always @(posedge c or posedge ar)
		if (ar) Q <= SR_VALUE;
		else if (HAS_SR && SR) Q <= SR_VALUE;
		else if (CE) Q <= D;
endmodule

// RAM block: 512 x 8, synchronous, one port. EN = 0: nothing happens;
// WE = 1: write DI (DO holds); WE = 0: DO <= word at ADDR. Byte i of INIT is
// the initial content of address i. CLK_POL = 0: falling edge.
module RF_RAM512X8 #(
	parameter [4095:0] INIT = 4096'd0,
	parameter CLK_POL = 1
) (
	input CLK, EN, WE,
	input [8:0] ADDR,
	input [7:0] DI,
	output reg [7:0] DO
);
	reg [7:0] mem [0:511];
	integer i;
	initial begin
		DO = 8'd0;
		for (i = 0; i < 512; i = i + 1)
			mem[i] = INIT[8 * i +: 8];
	end
	wire clk = CLK_POL ? CLK : ~CLK;
	always @(posedge clk)
		if (EN) begin
			if (WE) mem[ADDR] <= DI;
			else DO <= mem[ADDR];
		end
endmodule

// Tri-state driver of a pin: Y = E ? A : z. Y must be a top-level inout
// (or output) port bit; rf_pnr maps A and E to the I/O tile's O and OE.
module RF_TBUF (input A, input E, output Y);
	assign Y = E ? A : 1'bz;
endmodule
