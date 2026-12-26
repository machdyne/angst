// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Yosys techmap: memory_libmap's $__RF_RAM512X8_ -> RF_RAM512X8.

module \$__RF_RAM512X8_ (PORT_A_CLK, PORT_A_CLK_EN, PORT_A_WR_EN, PORT_A_ADDR, PORT_A_WR_DATA, PORT_A_RD_DATA);
	parameter INIT = 4096'd0;
	parameter PORT_A_CLK_POL = 1;
	parameter PORT_A_WIDTH = 8;
	input PORT_A_CLK, PORT_A_CLK_EN, PORT_A_WR_EN;
	input [8:0] PORT_A_ADDR;
	input [7:0] PORT_A_WR_DATA;
	output [7:0] PORT_A_RD_DATA;

	RF_RAM512X8 #(.INIT(INIT), .CLK_POL(PORT_A_CLK_POL)) _TECHMAP_REPLACE_ (
		.CLK(PORT_A_CLK), .EN(PORT_A_CLK_EN), .WE(PORT_A_WR_EN),
		.ADDR(PORT_A_ADDR), .DI(PORT_A_WR_DATA), .DO(PORT_A_RD_DATA));
endmodule
