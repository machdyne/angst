// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Angst Rasterfall fabric primitives (behavioural; the silicon versions
// replace rf_mux and the configuration storage with custom cells).

`default_nettype none

// Configuration multiplexer: in[0] is selected by the all-zero
// configuration; selections beyond N give 0.
module rf_mux #(
	parameter N = 2,
	parameter SW = 1
) (
	input wire [SW-1:0] sel,
	input wire [N-1:0] in,
	output wire out
);
	wire [(1 << SW)-1:0] padded;
	generate
		if (N == (1 << SW)) begin : g_full
			assign padded = in;
		end else begin : g_pad
			assign padded = {{((1 << SW) - N){1'b0}}, in};
		end
	endgenerate
	assign out = padded[sel];
endmodule

// Logic cell: LUT4, carry, D flip-flop.
// cfg[15:0] INIT, cfg[16] I3_CI, cfg[17] FF_EN, cfg[18] SR_VALUE,
// cfg[19] SR_ASYNC.
// The flip-flop stores q ^ SR_VALUE, so that set and reset are both a
// clear of the stored bit (one flip-flop type on every target).
module rf_lc (
	input wire [19:0] cfg,
	input wire [3:0] i,
	input wire ci,
	input wire clk,
	input wire ce,
	input wire sr,
	input wire gsr,          // global: hold at SR_VALUE (fabric disabled)
	output wire o,
	output wire co
);
	wire [15:0] init = cfg[15:0];
	wire i3ci = cfg[16];
	wire ffen = cfg[17];
	wire srval = cfg[18];
	wire srasync = cfg[19];

	wire i3 = i3ci ? ci : i[3];
	wire f = init[{i3, i[2], i[1], i[0]}];
	assign co = (i[1] & i[2]) | (i[1] & ci) | (i[2] & ci);

	wire arst = gsr | (srasync & sr);
	reg qs;
`ifdef RF_FORMAL
	initial qs = 1'b0;     // the state the global set/reset leaves behind
`endif
	always @(posedge clk or posedge arst)
		if (arst)
			qs <= 1'b0;
		else if (sr & ~srasync)
			qs <= 1'b0;
		else if (ce)
			qs <= f ^ srval;

	assign o = ffen ? (qs ^ srval) : f;
endmodule


`default_nettype wire
