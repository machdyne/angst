// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// rf_ram for GF180MCU: one gf180mcu_fd_ip_sram__sram512x8m8wm1 per block.
// Same ports and protocol as rtl/prims/rf_ram.v; use it instead of that
// file (Makefile RAM=..., asic/syn_fabric.ys.in).
//
// User port: 512 x 8, one macro access per clock, as rf_ram.
// Configuration view (128 x 32): the macro is 8 bits wide, so
//   cfg_we: the word is latched and written as bytes 0..3 in the next
//           4 clocks (cfg_busy = 1 during them);
//   cfg_re: bytes 0..3 of the word are read in the next 5 clocks
//           (address phase + data phase overlap); cfg_rdata holds the word
//           from the first clock with cfg_busy = 0.
// The fabric holds cfg_ready low while cfg_busy is 1.

`default_nettype none

module rf_ram #(
	// accepted for port compatibility; the SRAM macro has no initial
	// contents (it is loaded through the configuration port)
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
	// sequencer: op 0 idle, 1 write, 2 read; step = byte index (read: 0..4)
	reg [1:0] op;
	reg [2:0] step;
	reg [6:0] word;
	reg [31:0] wbuf;
	reg [31:0] rbuf;

	assign cfg_busy = op != 2'd0;

	wire seq_w = op == 2'd1;
	wire seq_r = op == 2'd2 && step < 3'd4;
	wire [8:0] a = ramcfg ? {word, step[1:0]} : addr;
	wire [7:0] d = ramcfg ? wbuf[{step[1:0], 3'd0} +: 8] : di;
	wire w = ramcfg ? seq_w : (en & we);
	wire c = ramcfg ? (seq_w | seq_r) : en;
	wire [7:0] q;

	gf180mcu_fd_ip_sram__sram512x8m8wm1 mem (
		.CLK(clk), .CEN(~c), .GWEN(~w), .WEN(8'h00),
		.A(a), .D(d), .Q(q)
	);

	always @(posedge clk) begin
		if (!ramcfg) begin
			op <= 2'd0;
		end else case (op)
			2'd0: begin
				step <= 3'd0;
				word <= cfg_addr;
				wbuf <= cfg_wdata;
				if (cfg_we) op <= 2'd1;
				else if (cfg_re) op <= 2'd2;
			end
			2'd1: begin
				step <= step + 3'd1;
				if (step == 3'd3) op <= 2'd0;
			end
			default: begin
				// byte step-1 arrives while byte step is addressed
				if (step != 3'd0) rbuf[{step[1:0] - 2'd1, 3'd0} +: 8] <= q;
				step <= step + 3'd1;
				if (step == 3'd4) op <= 2'd0;
			end
		endcase
	end

	assign dout = q;
	assign cfg_rdata = rbuf;

	initial begin op = 2'd0; step = 3'd0; rbuf = 32'd0; end
endmodule

`default_nettype wire
