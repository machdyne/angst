// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Configuration port test: every tile word written and read back (only
// implemented bits stored), ID, GEOMETRY, CONTROL, RAM contents.
// Defines: FABRIC (module name), MASKS (hex file), GEOM (expected word),
// NRAM (RAM blocks), NIO.
`timescale 1ns/1ps
module tb_cfg;
	reg clk = 0, rst_n = 0;
	always #5 clk = ~clk;
	reg [15:0] addr = 0; reg we = 0, re = 0; reg [31:0] wdata = 0;
	wire ready, rvalid; wire [31:0] rdata;
	wire [`NIO-1:0] po, poe, ppu, pst; wire en;
	`FABRIC dut (.cfg_clk(clk), .cfg_rst_n(rst_n), .cfg_addr(addr), .cfg_we(we),
		.cfg_wdata(wdata), .cfg_re(re), .cfg_ready(ready), .cfg_rvalid(rvalid),
		.cfg_rdata(rdata), .clk_int(clk), .pad_in({`NIO{1'b0}}), .pad_out(po),
		.pad_oe(poe), .pad_pu(ppu), .pad_st(pst), .enabled(en));
	reg [31:0] masks [0:4095];
	integer i, errors = 0;
	reg [31:0] got;

	function [31:0] pat; input [15:0] a; input [31:0] seed;
		pat = {a, ~a} ^ (seed * 32'h9E3779B1) ^ {a[7:0], a[15:8], a};
	endfunction

	// a request is accepted at the rising edge where cfg_ready is 1
	task wr(input [15:0] a, input [31:0] d); begin
		@(negedge clk); while (!ready) @(negedge clk);
		addr = a; wdata = d; we = 1; @(negedge clk); we = 0; end endtask
	task rd(input [15:0] a, output [31:0] d); begin
		@(negedge clk); while (!ready) @(negedge clk);
		addr = a; re = 1; @(negedge clk); re = 0;
		@(posedge clk); #1; while (!rvalid) begin @(posedge clk); #1; end d = rdata; end endtask

	initial begin
		$readmemh(`MASKS, masks);
		#22 rst_n = 1;
		for (i = 0; i < 4096; i = i + 1) wr(i, pat(i, 1));
		for (i = 0; i < 4096; i = i + 1) begin
			rd(i, got);
			if (got !== (pat(i, 1) & masks[i])) begin
				errors = errors + 1;
				if (errors < 5) $display("tile word %h: got %h exp %h", i, got, pat(i, 1) & masks[i]);
			end
		end
		rd(16'h7F00, got); if (got !== 32'h4C534152) begin errors = errors + 1; $display("ID %h", got); end
		rd(16'h7F01, got); if (got !== `GEOM) begin errors = errors + 1; $display("GEOMETRY %h", got); end
		rd(16'h7F02, got); if (got !== 0) begin errors = errors + 1; $display("CONTROL %h", got); end
		if (poe !== 0 || en !== 0) begin errors = errors + 1; $display("outputs enabled while disabled"); end
		// RAM: invisible without RAMCFG, then write/read all words
		wr(16'h1000, 32'h12345678); rd(16'h1000, got);
		if (got !== 0) begin errors = errors + 1; $display("RAM visible without RAMCFG"); end
		wr(16'h7F02, 32'h4);
		for (i = 0; i < `NRAM * 128; i = i + 1) wr(16'h1000 + i, pat(i, 7));
		for (i = 0; i < `NRAM * 128; i = i + 1) begin
			rd(16'h1000 + i, got);
			if (got !== pat(i, 7)) begin errors = errors + 1;
				if (errors < 8) $display("RAM word %h: got %h exp %h", i, got, pat(i, 7)); end
		end
		rd(16'h7F02, got); if (got !== 4) begin errors = errors + 1; $display("CONTROL rb %h", got); end
		// rewrite tile words with same value: still equal
		for (i = 0; i < 4096; i = i + 1) if (masks[i] != 0) wr(i, 0);
		for (i = 0; i < 4096; i = i + 1) begin rd(i, got); if (got !== 0) errors = errors + 1; end
		if (errors == 0) $display("PASS tb_cfg %s", `MASKS); else $display("FAIL tb_cfg: %0d errors", errors);
		$finish;
	end
endmodule
