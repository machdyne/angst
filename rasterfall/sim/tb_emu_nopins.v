// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Build A without user I/O pins (RF_NOPINS, e.g. Mozart ML1): load the
// blink image for r2x2 over UART, read back, enable, and check that the LED
// follows q[1] of a reference counter (en reads 1). Define CFGHEX.
`timescale 1ns/1ps
module tb_emu_nopins;
	localparam CPB = 8;
	reg clk = 0; always #5 clk = ~clk;
	reg rx = 1; wire tx; wire [0:0] led;
	rasterfall_emu_top #(.CLK_HZ(CPB * 1000), .BAUD(1000), .DIV(3), .NPIN(1), .NLED(1), .LED_INV(1)) top (
		.clk(clk), .uart_rx(rx), .uart_tx(tx), .led(led));
	task send(input [7:0] b); integer i; begin
		rx = 0; repeat (CPB) @(posedge clk);
		for (i = 0; i < 8; i = i + 1) begin rx = b[i]; repeat (CPB) @(posedge clk); end
		rx = 1; repeat (CPB) @(posedge clk); end endtask
	task recv(output [7:0] b); integer i; begin
		@(negedge tx); repeat (CPB + CPB / 2) @(posedge clk);
		for (i = 0; i < 8; i = i + 1) begin b[i] = tx; repeat (CPB) @(posedge clk); end end endtask
	task send32(input [31:0] d); begin send(d[7:0]); send(d[15:8]); send(d[23:16]); send(d[31:24]); end endtask
	task recv32(output [31:0] d); reg [7:0] b0, b1, b2, b3; begin
		recv(b0); recv(b1); recv(b2); recv(b3); d = {b3, b2, b1, b0}; end endtask
	reg [15:0] addrs [0:4095]; reg [31:0] datas [0:4095];
	integer n = 0, i, j, fd, errors = 0, toggles = 0;
	reg [15:0] fa; reg [31:0] fdat, got; reg [7:0] ack; reg last;
	reg [3:0] ref = 0; reg run = 0;
	always @(posedge top.uclk) if (run) ref <= ref + 1'b1;
	reg [3:0] pref;     // the counter when the bridge reads a 'P'
	always @(posedge clk) if (top.bridge.rx_valid && top.bridge.rx_byte == "P") pref <= ref;
	initial begin
		fd = $fopen(`CFGHEX, "r");
		while ($fscanf(fd, "%h %h\n", fa, fdat) == 2) begin addrs[n] = fa; datas[n] = fdat; n = n + 1; end
		$fclose(fd);
		repeat (300) @(posedge clk);
		send("I"); recv32(got); if (got !== 32'h4C534152) errors = errors + 1; recv32(got);
		if (got !== 32'h10021845) begin errors = errors + 1; $display("GEOMETRY %h", got); end
		for (i = 0; i < n; i = i + 16) begin
			send("B"); send(addrs[i][7:0]); send(addrs[i][15:8]); send(8'd16); send(8'd0);
			for (j = 0; j < 16; j = j + 1) send32(datas[i + j]);
			recv(ack); if (ack !== "k") errors = errors + 1;
		end
		for (i = 0; i < n; i = i + 16) begin
			send("D"); send(addrs[i][7:0]); send(addrs[i][15:8]); send(8'd16); send(8'd0);
			for (j = 0; j < 16; j = j + 1) begin recv32(got); if (got !== datas[i + j]) errors = errors + 1; end
		end
		send("?"); recv(ack); if (ack !== "?") begin errors = errors + 1; $display("no ? reply"); end
		@(negedge top.uclk); send("W"); send(8'h02); send(8'h7F); send32(32'h1); recv(ack);
		// align the reference with the fabric's start (flip-flops at 0)
		@(posedge top.uclk); #1; ref = 4'd0;
		@(negedge top.uclk); ref = top.fabric.core.pad_out[3:0]; run = 1;
		last = led;
		for (i = 0; i < 400; i = i + 1) begin
			@(negedge top.uclk);
			if (led !== ~ref[1]) begin errors = errors + 1; if (errors < 5) $display("led %b ref q1 %b", led, ref[1]); end
			if (led !== last) toggles = toggles + 1; last = led;
		end
		send("P"); recv32(got);
		if (got[3:0] !== pref && got[3:0] !== pref + 4'd1) begin errors = errors + 1; $display("P %h ref %h", got, pref); end
		if (errors == 0 && toggles > 50) $display("PASS tb_emu_nopins: UART load, readback, LED follows q[1] (%0d toggles)", toggles);
		else $display("FAIL tb_emu_nopins: %0d errors, %0d toggles", errors, toggles);
		$finish;
	end
endmodule
