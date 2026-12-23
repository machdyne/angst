// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// rf_ram for GF180MCU: one gf180mcu_fd_ip_sram__sram512x8m8wm1 per block.
// Same ports as rf_ram (rtl/prims/rf_prims.v); read with -overwrite.
//
// User port: 512 x 8, one macro access per clock, as rf_ram.
// Config view (128 x 32): the macro is 8 bits wide, so a word is written
// as four byte writes (cfg_we latches the word, then 4 clocks) and read by
// scanning the 4 bytes of cfg_addr continuously (valid ~5 clocks after
// cfg_addr settles). TRIAL: the fabric's cfg_ready / readback latency do
// not yet account for this; the loader must space RAM accesses by >= 5
// cfg clocks. busy is kept internal.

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
	reg [31:0] wbuf;
	reg [6:0] waddr;
	reg [2:0] wcnt;		// 4 = idle
	reg [1:0] rcnt, rcnt_d;
	reg rv;
	reg [31:0] shadow;
	wire busy = ~wcnt[2];

	wire [1:0] bsel = busy ? wcnt[1:0] : rcnt;
	wire [8:0] a = ramcfg ? {busy ? waddr : cfg_addr, bsel} : addr;
	wire [7:0] d = ramcfg ? wbuf[{wcnt[1:0], 3'd0} +: 8] : di;
	wire w = ramcfg ? busy : (en & we);
	wire c = ramcfg ? 1'b1 : en;
	wire [7:0] q;

	gf180mcu_fd_ip_sram__sram512x8m8wm1 mem (
		.CLK(clk), .CEN(~c), .GWEN(~w), .WEN(8'h00),
		.A(a), .D(d), .Q(q)
	);

	always @(posedge clk) begin
		if (!ramcfg) begin
			wcnt <= 3'd4; rv <= 1'b0;
		end else if (cfg_we && !busy) begin
			wbuf <= cfg_wdata; waddr <= cfg_addr; wcnt <= 3'd0; rv <= 1'b0;
		end else if (busy) begin
			wcnt <= wcnt + 3'd1; rv <= 1'b0;
		end else begin
			rcnt <= rcnt + 2'd1; rcnt_d <= rcnt; rv <= 1'b1;
		end
		if (rv) shadow[{rcnt_d, 3'd0} +: 8] <= q;
	end

	assign dout = q;
	assign cfg_rdata = shadow;

	initial begin wcnt = 3'd4; rcnt = 2'd0; rcnt_d = 2'd0; rv = 1'b0; end
endmodule
