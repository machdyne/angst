// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Rasterfall user primitives (simulation models and Yosys black boxes).

module RF_LUT4 #(parameter [15:0] INIT = 16'h0000) (input I0, I1, I2, I3, output O);
	assign O = INIT[{I3, I2, I1, I0}];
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
