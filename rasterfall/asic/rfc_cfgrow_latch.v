// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// rfc_cfgrow for GF180MCU built from standard cells: one latch
// (latq_1, 43.9 um²) per implemented bit instead of a flip-flop (63.7 um²).
// Same ports as the behavioural model in rtl/prims/rfc_models.v (compile
// that with -DRF_LATCH_ROWS so it leaves rfc_cfgrow out).
//
// The word line opens the row's latches in the low phase of clk only
// (wlg = wl & ~clk). The fabric drives wl and d from registers that change
// only at the rising edge, and holds cfg_ready low in the clock after a
// write, so d is stable while a row is open and wl cannot glitch while clk
// is low. Result: the row takes d at the end of the clock where wl is 1,
// as the behavioural model does. Cells are instantiated so synthesis
// keeps this structure.

`default_nettype none

module rfc_cfgrow #(
	parameter [31:0] MASK = 32'hFFFFFFFF
) (
	input wire clk,
	input wire wl,
	input wire [31:0] d,
	output wire [31:0] q,
	input wire rl,
	output wire [31:0] rbl
);
	wire clkn, wlg;
	gf180mcu_fd_sc_mcu7t5v0__inv_1 u_clkn (.I(clk), .ZN(clkn));
	gf180mcu_fd_sc_mcu7t5v0__and2_1 u_wl (.A1(wl), .A2(clkn), .Z(wlg));

	genvar i;
	generate
		for (i = 0; i < 32; i = i + 1) begin : g_bit
			if (MASK[i]) begin : g_cell
				gf180mcu_fd_sc_mcu7t5v0__latq_1 u_lat (.D(d[i]), .E(wlg), .Q(q[i]));
			end else begin : g_none
				assign q[i] = 1'b0;
			end
		end
	endgenerate

	assign rbl = rl ? q : 32'd0;
endmodule

`default_nettype wire
