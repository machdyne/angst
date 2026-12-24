// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Functional simulation models (our own, no timing) of the GF180MCU 7-track
// cells that asic/rfc_cfgrow_latch.v instantiates.

`default_nettype none

module gf180mcu_fd_sc_mcu7t5v0__inv_1 (input wire I, output wire ZN);
	assign ZN = ~I;
endmodule

module gf180mcu_fd_sc_mcu7t5v0__and2_1 (input wire A1, input wire A2, output wire Z);
	assign Z = A1 & A2;
endmodule

// transparent while E = 1
module gf180mcu_fd_sc_mcu7t5v0__latq_1 (input wire D, input wire E, output reg Q);
	always @(*)
		if (E) Q = D;
endmodule

`default_nettype wire
