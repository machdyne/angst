// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Angst Rasterfall UART bridge (emulation build A): host commands to the
// fabric configuration port. 8N1, little-endian.
//   'I'                          -> ID, GEOMETRY (8 bytes)
//   'R' addr(2)                  -> data (4)
//   'W' addr(2) data(4)          -> 'k'
//   'B' addr(2) count(2) data*4  -> 'k'
//   'D' addr(2) count(2)         -> data*4
//   'P'                          -> fabric outputs (4): bit n = IO n driving 1
//   anything else                -> '?'
// Until the first byte arrives it sends "RF!\r\n" every BEACON_CLKS clocks
// (0 = never), so a terminal shows that the gateware runs and transmits.

`default_nettype none

module rasterfall_uart #(
	parameter CLKS_PER_BIT = 48,
	parameter BEACON_CLKS = 0
) (
	input wire clk,
	input wire rst_n,
	input wire rx,
	output reg tx,

	output reg [15:0] cfg_addr,
	output reg cfg_we,
	output reg [31:0] cfg_wdata,
	output reg cfg_re,
	input wire cfg_ready,
	input wire cfg_rvalid,
	input wire [31:0] cfg_rdata,
	input wire [31:0] pads           // fabric outputs, for 'P'
);
	localparam CW = $clog2(CLKS_PER_BIT * 2);
	localparam integer HALF_I = CLKS_PER_BIT / 2;
	localparam integer LAST_I = CLKS_PER_BIT - 1;
	localparam [CW-1:0] HALF = HALF_I[CW-1:0];
	localparam [CW-1:0] LAST = LAST_I[CW-1:0];

	// ------------------------------------------------------------ receiver
	reg [1:0] rx_s;
	always @(posedge clk) rx_s <= {rx_s[0], rx};
	wire rxd = rx_s[1];
	reg [CW-1:0] rx_cnt;
	reg [3:0] rx_bit;
	reg [7:0] rx_sh;
	reg rx_busy;
	reg rx_valid;
	reg [7:0] rx_byte;
	always @(posedge clk or negedge rst_n)
		if (!rst_n) begin
			rx_busy <= 1'b0; rx_valid <= 1'b0; rx_cnt <= 0; rx_bit <= 0;
			rx_sh <= 8'd0; rx_byte <= 8'd0;
		end else begin
			rx_valid <= 1'b0;
			if (!rx_busy) begin
				if (!rxd) begin
					rx_busy <= 1'b1;
					rx_cnt <= HALF;
					rx_bit <= 4'd0;
				end
			end else if (rx_cnt != 0) begin
				rx_cnt <= rx_cnt - 1'b1;
			end else begin
				rx_cnt <= LAST;
				rx_bit <= rx_bit + 1'b1;
				if (rx_bit == 4'd0) begin
					if (rxd) rx_busy <= 1'b0;          // false start
				end else if (rx_bit <= 4'd8) begin
					rx_sh <= {rxd, rx_sh[7:1]};
				end else begin
					rx_busy <= 1'b0;
					if (rxd) begin                     // stop bit
						rx_valid <= 1'b1;
						rx_byte <= rx_sh;
					end
				end
			end
		end

	// ------------------------------------------------------------ transmitter
	reg [CW-1:0] tx_cnt;
	reg [3:0] tx_bit;
	reg [9:0] tx_sh;
	reg tx_busy;
	reg tx_start;
	reg [7:0] tx_byte;
	always @(posedge clk or negedge rst_n)
		if (!rst_n) begin
			tx <= 1'b1; tx_busy <= 1'b0; tx_cnt <= 0; tx_bit <= 0; tx_sh <= 10'h3FF;
		end else if (!tx_busy) begin
			if (tx_start) begin
				tx_sh <= {1'b1, tx_byte, 1'b0};
				tx_busy <= 1'b1;
				tx_bit <= 4'd0;
				tx_cnt <= 0;
			end
		end else if (tx_cnt != 0) begin
			tx_cnt <= tx_cnt - 1'b1;
		end else if (tx_bit == 4'd10) begin
			tx_busy <= 1'b0;
		end else begin
			tx <= tx_sh[0];
			tx_sh <= {1'b1, tx_sh[9:1]};
			tx_bit <= tx_bit + 1'b1;
			tx_cnt <= LAST;
		end

	// ------------------------------------------------------------ commands
	localparam S_CMD = 4'd0, S_A0 = 4'd1, S_A1 = 4'd2, S_C0 = 4'd3, S_C1 = 4'd4,
	           S_D = 4'd5, S_WR = 4'd6, S_RD = 4'd7, S_RW = 4'd8, S_TX = 4'd9,
	           S_TXW = 4'd10, S_NEXT = 4'd11, S_ACK = 4'd12;
	reg [3:0] st, after_tx;
	reg [7:0] cmd;
	reg [15:0] count;
	reg [1:0] nb;            // byte index within a word
	reg [39:0] sh;           // bytes to send, LSB first
	reg [2:0] ntx;           // bytes left to send

	wire is_write = cmd == "W" || cmd == "B";

	reg heard;
	reg [31:0] bcnt;
	wire beacon = BEACON_CLKS != 0 && !heard && bcnt == BEACON_CLKS - 1;
	always @(posedge clk or negedge rst_n)
		if (!rst_n) begin
			heard <= 1'b0;
			bcnt <= 32'd0;
		end else begin
			if (rx_valid) heard <= 1'b1;
			bcnt <= beacon ? 32'd0 : bcnt + 1'b1;
		end

	always @(posedge clk or negedge rst_n)
		if (!rst_n) begin
			st <= S_CMD; after_tx <= S_CMD; cmd <= 8'd0; count <= 16'd0; nb <= 2'd0;
			sh <= 40'd0; ntx <= 3'd0; cfg_addr <= 16'd0; cfg_we <= 1'b0; cfg_re <= 1'b0;
			cfg_wdata <= 32'd0; tx_start <= 1'b0; tx_byte <= 8'd0;
		end else begin
			cfg_we <= 1'b0;
			cfg_re <= 1'b0;
			tx_start <= 1'b0;
			case (st)
			S_CMD:
				if (beacon && !rx_valid) begin
					sh <= {8'h0A, 8'h0D, "!", "F", "R"};   // "RF!" CR LF
					ntx <= 3'd5;
					after_tx <= S_CMD;
					st <= S_TX;
				end else if (rx_valid) begin
					cmd <= rx_byte;
					count <= 16'd1;
					nb <= 2'd0;
					if (rx_byte == "I") begin
						cmd <= "D";
						cfg_addr <= 16'h7F00;
						count <= 16'd2;
						st <= S_RD;
					end else if (rx_byte == "P") begin
						sh <= {8'd0, pads};
						ntx <= 3'd4;
						after_tx <= S_CMD;
						st <= S_TX;
					end else if (rx_byte == "R" || rx_byte == "W" || rx_byte == "B" || rx_byte == "D")
						st <= S_A0;
					else begin             // unknown command: answer '?'
						sh <= {32'd0, "?"};
						ntx <= 3'd1;
						after_tx <= S_CMD;
						st <= S_TX;
					end
				end
			S_A0: if (rx_valid) begin cfg_addr[7:0] <= rx_byte; st <= S_A1; end
			S_A1: if (rx_valid) begin
				cfg_addr[15:8] <= rx_byte;
				if (cmd == "B" || cmd == "D") st <= S_C0;
				else if (cmd == "W") st <= S_D;
				else st <= S_RD;
			end
			S_C0: if (rx_valid) begin count[7:0] <= rx_byte; st <= S_C1; end
			S_C1: if (rx_valid) begin
				count[15:8] <= rx_byte;
				if ({rx_byte, count[7:0]} == 16'd0)
					st <= (cmd == "B") ? S_ACK : S_CMD;
				else
					st <= is_write ? S_D : S_RD;
			end
			S_D: if (rx_valid) begin
				sh <= {8'd0, rx_byte, sh[31:8]};
				nb <= nb + 1'b1;
				if (nb == 2'd3) st <= S_WR;
			end
			S_WR: if (cfg_ready) begin
				cfg_we <= 1'b1;
				cfg_wdata <= sh[31:0];
				st <= S_NEXT;
			end
			S_RD: if (cfg_ready) begin
				cfg_re <= 1'b1;
				st <= S_RW;
			end
			S_RW: if (cfg_rvalid) begin
				sh <= {8'd0, cfg_rdata};
				ntx <= 3'd4;
				after_tx <= S_NEXT;
				st <= S_TX;
			end
			S_TX:
				if (ntx == 0) st <= after_tx;
				else if (!tx_busy && !tx_start) begin
					tx_byte <= sh[7:0];
					sh <= {8'd0, sh[39:8]};
					ntx <= ntx - 1'b1;
					tx_start <= 1'b1;
					st <= S_TXW;
				end
			S_TXW: st <= S_TX;   // one cycle for tx_busy to rise
			S_NEXT: begin
				count <= count - 1'b1;
				cfg_addr <= cfg_addr + 1'b1;
				if (count == 16'd1)
					st <= is_write ? S_ACK : S_CMD;
				else
					st <= is_write ? S_D : S_RD;
			end
			S_ACK: begin
				sh <= {32'd0, "k"};
				ntx <= 3'd1;
				after_tx <= S_CMD;
				st <= S_TX;
			end
			default: st <= S_CMD;
			endcase
		end
endmodule

`default_nettype wire
