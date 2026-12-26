// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Yosys techmap: $alu -> Rasterfall carry chain. Each bit is one logic cell:
// RF_CARRY (CO = MAJ(I1, I2, CI), the cell's carry logic) and RF_LUT4 for
// the sum (I1 ^ I2 ^ CI, with CI on I3 through I3_CI). rf_pnr packs the
// pair into one cell with A on pin I1 and B on pin I2. Narrow adders (under
// 3 bits) stay in plain LUTs.

(* techmap_celltype = "$alu" *)
module rf_alu (A, B, CI, BI, X, Y, CO);
	parameter A_SIGNED = 0;
	parameter B_SIGNED = 0;
	parameter A_WIDTH = 1;
	parameter B_WIDTH = 1;
	parameter Y_WIDTH = 1;
	input [A_WIDTH-1:0] A;
	input [B_WIDTH-1:0] B;
	input CI, BI;
	output [Y_WIDTH-1:0] X, Y, CO;

	generate
		if (Y_WIDTH < 3) begin : g_fail
			wire _TECHMAP_FAIL_ = 1;
		end else begin : g_chain
			wire [Y_WIDTH-1:0] AA, BX, BB;
			\$pos #(.A_SIGNED(A_SIGNED), .A_WIDTH(A_WIDTH), .Y_WIDTH(Y_WIDTH)) a_ext (.A(A), .Y(AA));
			\$pos #(.A_SIGNED(B_SIGNED), .A_WIDTH(B_WIDTH), .Y_WIDTH(Y_WIDTH)) b_ext (.A(B), .Y(BX));
			assign BB = BI ? ~BX : BX;
			wire [Y_WIDTH:0] C;
			assign C[0] = CI;
			genvar i;
			for (i = 0; i < Y_WIDTH; i = i + 1) begin : g_bit
				RF_CARRY carry (.I1(AA[i]), .I2(BB[i]), .CI(C[i]), .CO(C[i+1]));
				RF_LUT4 #(.INIT(16'hC33C)) sum (.I0(1'b0), .I1(AA[i]), .I2(BB[i]), .I3(C[i]), .O(Y[i]));
			end
			assign CO = C[Y_WIDTH:1];
			assign X = AA ^ BB;
		end
	endgenerate
endmodule
