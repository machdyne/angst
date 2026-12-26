// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// rf_ram: RAM block, 512 x 8 user port, 128 x 32 configuration view.
// Behavioural model for simulation and FPGA emulation (one 32-bit word per
// access, so cfg_busy is always 0). The GF180MCU implementation
// (asic/rf_ram_gf180.v) has the same ports and uses cfg_busy.
//
// Configuration protocol (both implementations): while ramcfg = 1 the
// block belongs to the configuration port; cfg_we writes cfg_wdata to word
// cfg_addr, cfg_re starts a read of word cfg_addr. cfg_rdata is valid in
// the first clock where cfg_busy is 0 after the request (the next clock
// here). No new request while cfg_busy = 1 (the fabric holds cfg_ready low).

`default_nettype none

// RAM block, 512 x 8, single port with synchronous read, stored as
// 128 x 32 with byte enables. While ramcfg is 1 the configuration side owns
// the port (clk is then the configuration clock): 32-bit words, byte i of
// word w = RAM address 4w+i; cfg_rdata is the word at the cfg_addr of the
// previous clock. The user port is idle meanwhile; dout holds during writes.
module rf_ram #(
	// initial contents (baked builds and simulation): byte i at INIT[8*i +: 8]
	parameter [4095:0] INIT = 4096'd0
) (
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
	input wire cfg_re,
	output wire [31:0] cfg_rdata,
	output wire cfg_busy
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
	assign cfg_busy = 1'b0;	// one-clock word access, never busy

	integer i;
	initial begin
		q = 32'd0; bsel = 2'd0;
		for (i = 0; i < 128; i = i + 1)
			mem[i] = INIT[32 * i +: 32];
	end
endmodule

`default_nettype wire
