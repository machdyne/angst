// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Angst Rasterfall custom cells: behavioural models. The silicon cells
// (layout, LEF, Liberty) will replace these for the GF180MCU build; these
// models define what each cell must do and are what the tests and the
// std/custom equivalence check run on.

`default_nettype none

`ifndef RF_LATCH_ROWS   // asic/rfc_cfgrow_latch.v replaces this row on GF180MCU
// Configuration bit cells, one row of 32 sharing a write word line wl and a
// read word line rl. Each bit is a static latch (two cross-coupled
// inverters) written through a transmission gate while wl is high, and read
// through a separate port onto its column's bit line while rl is high, so
// reading can never disturb the stored value. MASK marks the bits that
// exist (the others are not built and read 0). The model captures d on the
// configuration clock edge while wl is high, which is how the configuration
// port drives the word lines (one word per clock).
module rfc_cfgrow #(
	parameter [31:0] MASK = 32'hFFFFFFFF
) (
	input wire clk,
	input wire wl,
	input wire [31:0] d,
	output wire [31:0] q,
	input wire rl,
	output wire [31:0] rbl   // this row's contribution to the bit lines (wired OR)
);
	reg [31:0] bits;
	always @(posedge clk)
		if (wl)
			bits <= d;
	assign q = bits & MASK;
	assign rbl = rl ? q : 32'd0;
endmodule
`endif


// Routing multiplexer: the select field is decoded to one transmission gate
// per input; a buffer at the output restores the level. in[0] is selected by
// the all-zero configuration; selections beyond N give 0.
module rfc_mux #(
	parameter N = 2,
	parameter SW = 1
) (
	input wire [SW-1:0] sel,
	input wire [N-1:0] in,
	output wire out
);
	wire [(1 << SW)-1:0] onehot = {{((1 << SW) - 1){1'b0}}, 1'b1} << sel;
	wire [N-1:0] pass = in & onehot[N-1:0];   // the gate that is on
	assign out = |pass;
endmodule

`default_nettype wire
