// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Yosys techmap: generic LUTs and flip-flops -> Rasterfall primitives.

module \$lut (A, Y);
	parameter WIDTH = 0;
	parameter LUT = 0;
	input [WIDTH-1:0] A;
	output Y;
	generate
		if (WIDTH == 1)
			RF_LUT4 #(.INIT({8{LUT[1:0]}})) _TECHMAP_REPLACE_ (.I0(A[0]), .I1(1'b0), .I2(1'b0), .I3(1'b0), .O(Y));
		else if (WIDTH == 2)
			RF_LUT4 #(.INIT({4{LUT[3:0]}})) _TECHMAP_REPLACE_ (.I0(A[0]), .I1(A[1]), .I2(1'b0), .I3(1'b0), .O(Y));
		else if (WIDTH == 3)
			RF_LUT4 #(.INIT({2{LUT[7:0]}})) _TECHMAP_REPLACE_ (.I0(A[0]), .I1(A[1]), .I2(A[2]), .I3(1'b0), .O(Y));
		else if (WIDTH == 4)
			RF_LUT4 #(.INIT(LUT[15:0])) _TECHMAP_REPLACE_ (.I0(A[0]), .I1(A[1]), .I2(A[2]), .I3(A[3]), .O(Y));
		else
			wire _TECHMAP_FAIL_ = 1;
	endgenerate
endmodule

(* techmap_celltype = "$_DFFE_PP_ $_DFFE_NP_" *)
module rf_dffe (D, C, E, Q);
	parameter _TECHMAP_CELLTYPE_ = "";
	input D, C, E;
	output Q;
	localparam INV = _TECHMAP_CELLTYPE_ == "$_DFFE_NP_";
	RF_FF #(.CLK_INV(INV), .HAS_SR(0), .SR_ASYNC(0), .SR_VALUE(0)) _TECHMAP_REPLACE_ (.D(D), .CLK(C), .CE(E), .SR(1'b0), .Q(Q));
endmodule

(* techmap_celltype = "$_SDFFE_PP0P_ $_SDFFE_PP1P_ $_SDFFE_NP0P_ $_SDFFE_NP1P_" *)
module rf_sdffe (D, C, R, E, Q);
	parameter _TECHMAP_CELLTYPE_ = "";
	input D, C, R, E;
	output Q;
	localparam INV = _TECHMAP_CELLTYPE_ == "$_SDFFE_NP0P_" || _TECHMAP_CELLTYPE_ == "$_SDFFE_NP1P_";
	localparam VAL = _TECHMAP_CELLTYPE_ == "$_SDFFE_PP1P_" || _TECHMAP_CELLTYPE_ == "$_SDFFE_NP1P_";
	RF_FF #(.CLK_INV(INV), .HAS_SR(1), .SR_ASYNC(0), .SR_VALUE(VAL)) _TECHMAP_REPLACE_ (.D(D), .CLK(C), .CE(E), .SR(R), .Q(Q));
endmodule

(* techmap_celltype = "$_DFFE_PP0P_ $_DFFE_PP1P_ $_DFFE_NP0P_ $_DFFE_NP1P_" *)
module rf_adffe (D, C, R, E, Q);
	parameter _TECHMAP_CELLTYPE_ = "";
	input D, C, R, E;
	output Q;
	localparam INV = _TECHMAP_CELLTYPE_ == "$_DFFE_NP0P_" || _TECHMAP_CELLTYPE_ == "$_DFFE_NP1P_";
	localparam VAL = _TECHMAP_CELLTYPE_ == "$_DFFE_PP1P_" || _TECHMAP_CELLTYPE_ == "$_DFFE_NP1P_";
	RF_FF #(.CLK_INV(INV), .HAS_SR(1), .SR_ASYNC(1), .SR_VALUE(VAL)) _TECHMAP_REPLACE_ (.D(D), .CLK(C), .CE(E), .SR(R), .Q(Q));
endmodule

// tri-state driver of an inout pin -> RF_TBUF (rf_pnr: I/O tile O and OE)
module \$_TBUF_ (input A, input E, output Y);
	RF_TBUF _TECHMAP_REPLACE_ (.A(A), .E(E), .Y(Y));
endmodule
