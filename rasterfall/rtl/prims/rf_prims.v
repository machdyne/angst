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

// RAM block, 512 x 8, single port with synchronous read, stored as
// 128 x 32 with byte enables. While ramcfg is 1 the configuration side owns
// the port (clk is then the configuration clock): 32-bit words, byte i of
// word w = RAM address 4w+i; cfg_rdata is the word at the cfg_addr of the
// previous clock. The user port is idle meanwhile; dout holds during writes.
module rf_ram (
	input wire clk,
	input wire en,
	input wire we,
	input wire [8:0] addr,
	input wire [7:0] di,
	output wire [7:0] dout,

	input wire ramcfg,
	input wire cfg_we,
	input wire [6:0] cfg_addr,
	input wire [31:0] cfg_wdata,
	output wire [31:0] cfg_rdata
);
	reg [31:0] mem [0:127];
	reg [31:0] q;
	reg [1:0] bsel;

	wire [6:0] wa = ramcfg ? cfg_addr : addr[8:2];
	wire [31:0] wd = ramcfg ? cfg_wdata : {4{di}};
	wire [3:0] be = ramcfg ? {4{cfg_we}} : ({3'd0, en & we} << addr[1:0]);
	wire rd = ramcfg | (en & ~we);

	always @(posedge clk) begin
		if (be[0]) mem[wa][7:0] <= wd[7:0];
		if (be[1]) mem[wa][15:8] <= wd[15:8];
		if (be[2]) mem[wa][23:16] <= wd[23:16];
		if (be[3]) mem[wa][31:24] <= wd[31:24];
		if (rd) begin
			q <= mem[wa];
			bsel <= addr[1:0];
		end
	end

	assign dout = q[{bsel, 3'd0} +: 8];
	assign cfg_rdata = q;

	initial begin q = 32'd0; bsel = 2'd0; end
endmodule

`default_nettype wire
