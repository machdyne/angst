// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Emulation build A test: load an image over the UART bridge ('B'), read
// it back ('D'), check 'I', enable, and compare the counter design with a
// reference counter on the same divided clock.
// Defines: CFGHEX (rf_pnr .cfg.hex), IO_EN, IO_RST, IO_Q0 (first q bit; q
// bits are on consecutive I/O as assigned by rf_pnr in this test).
`timescale 1ns/1ps
module tb_emu_a;
	localparam CPB = 8;
	reg clk = 0; always #5 clk = ~clk;
	reg rx = 1; wire tx;
	wire [`RF_NIO-1:0] io;
	reg [`RF_NIO-1:0] drive = 0, drive_en = 0;
	genvar k;
	generate for (k = 0; k < `RF_NIO; k = k + 1) begin : g
		assign io[k] = drive_en[k] ? drive[k] : 1'bz;
	end endgenerate
	wire [0:0] led;
	rasterfall_emu_top #(.CLK_HZ(CPB * 1000), .BAUD(1000), .DIV(3)) top (
		.clk(clk), .uart_rx(rx), .uart_tx(tx), .io(io), .led(led));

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
	integer n = 0, i, j, fd, errors = 0;
	reg [15:0] fa; reg [31:0] fdat, got; reg [7:0] ack;

	// reference counter on the same clock as the fabric's GCLK0 pin
	wire [7:0] rq; wire rnq7;
	counter ref (.clk(top.uclk), .en(io[`IO_EN]), .rst(io[`IO_RST]), .q(rq), .nq7(rnq7));

	initial begin
		fd = $fopen(`CFGHEX, "r");
		while ($fscanf(fd, "%h %h\n", fa, fdat) == 2) begin addrs[n] = fa; datas[n] = fdat; n = n + 1; end
		$fclose(fd);
		repeat (300) @(posedge clk);
		send("I"); recv32(got);
		if (got !== 32'h4C534152) begin errors = errors + 1; $display("ID %h", got); end
		recv32(got); $display("GEOMETRY %h", got);
		// load: one 'B' per tile (16 consecutive words)
		for (i = 0; i < n; i = i + 16) begin
			send("B"); send(addrs[i][7:0]); send(addrs[i][15:8]); send(8'd16); send(8'd0);
			for (j = 0; j < 16; j = j + 1) send32(datas[i + j]);
			recv(ack); if (ack !== "k") begin errors = errors + 1; $display("no ack"); end
		end
		// read back
		for (i = 0; i < n; i = i + 16) begin
			send("D"); send(addrs[i][7:0]); send(addrs[i][15:8]); send(8'd16); send(8'd0);
			for (j = 0; j < 16; j = j + 1) begin recv32(got);
				if (got !== datas[i + j]) begin errors = errors + 1;
					if (errors < 5) $display("readback %h: %h != %h", addrs[i + j], got, datas[i + j]); end end
		end
		$display("loaded and read back %0d words over UART, errors %0d", n, errors);
		// enable: drive en=1, rst=0
		drive_en[`IO_EN] = 1; drive[`IO_EN] = 1; drive_en[`IO_RST] = 1; drive[`IO_RST] = 1;
		send("W"); send(8'h02); send(8'h7F); send32(32'h1); recv(ack);
		repeat (40) @(posedge top.uclk);
		drive[`IO_RST] = 0;     // both counters reset, then count
		for (i = 0; i < 600; i = i + 1) begin
			@(negedge top.uclk);
			if (i == 300) drive[`IO_EN] = 0;
			if (i == 350) drive[`IO_EN] = 1;
			if (`QBITS !== rq) begin errors = errors + 1;
				if (errors < 5) $display("q fabric %h ref %h", `QBITS, rq); end
		end
		if (errors == 0) $display("PASS tb_emu_a: UART load, readback, ID, counter (q=%0d)", rq);
		else $display("FAIL tb_emu_a: %0d errors", errors);
		$finish;
	end
endmodule
