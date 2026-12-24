// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Functional simulation model of gf180mcu_fd_ip_sram__sram512x8m8wm1 (our
// own; same pins and cycle behaviour as the PDK model, no timing checks):
// CEN low = access; GWEN low = write; WEN[i] low = write bit i; Q updates
// on reads only and holds during writes.

`default_nettype none

module gf180mcu_fd_ip_sram__sram512x8m8wm1 (
	input wire CLK,
	input wire CEN,
	input wire GWEN,
	input wire [7:0] WEN,
	input wire [8:0] A,
	input wire [7:0] D,
	output reg [7:0] Q
);
	reg [7:0] mem [0:511];
	integer i;
	always @(posedge CLK)
		if (!CEN) begin
			if (!GWEN) mem[A] <= (mem[A] & WEN) | (D & ~WEN);
			else Q <= mem[A];
		end
	initial begin Q = 8'd0; for (i = 0; i < 512; i = i + 1) mem[i] = 8'd0; end
endmodule

`default_nettype wire
