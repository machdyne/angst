// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_spimem: an SPI F-RAM emulated in FPGA block RAM, for gateware
// builds without a real F-RAM. Same clock as Einfall (its SCK is
// clk/2, so the lines are sampled directly). 2-byte addresses; READ 0x03,
// WRITE 0x02, WREN 0x06, WRDI 0x04, RDSR 0x05. Writes need WREN like a
// real F-RAM and take effect at once (no busy time). The contents are
// lost at power-off; the image is preloaded from INIT at configuration.

`timescale 1ns/1ps
`default_nettype none

module einfall_spimem #(
    parameter ABITS = 15,               // 32 KB
    parameter INIT  = ""                // $readmemh file, one byte per line
) (
    input  wire clk,
    input  wire cs_n,
    input  wire sck,
    input  wire si,
    output wire so
);
    reg [7:0] mem [0:(1 << ABITS) - 1];
    initial if (INIT != "") $readmemh(INIT, mem);

    reg        sck_d = 1'b0, cs_d = 1'b1;
    reg [2:0]  bitn = 3'd0;
    reg [7:0]  isr = 8'd0;              // incoming
    reg [7:0]  osr = 8'd0;              // outgoing, MSB on SO
    reg [7:0]  cmd = 8'd0;
    reg [1:0]  phase = 2'd0;            // 0 command, 1-2 address, 3 data
    reg [ABITS-1:0] adr = 0;
    reg        wel = 1'b0, wren_p = 1'b0, wrdi_p = 1'b0;
    reg        load = 1'b0;             // put mem[adr] into osr
    reg [7:0]  q = 8'd0;                // block RAM read
    reg        load_d = 1'b0;
    reg [31:0] reads = 32'd0;           // data bytes read (simulation, statistics)

    assign so = osr[7];

    wire rise = sck && !sck_d && !cs_n;
    wire [7:0] inb = {isr[6:0], si};    // byte with this bit

    always @(posedge clk) q <= mem[adr];

    always @(posedge clk) begin
        sck_d <= sck;
        cs_d  <= cs_n;
        load  <= 1'b0;
        if (cs_n) begin
            bitn <= 3'd0; phase <= 2'd0;
            if (!cs_d) begin            // end of a command
                if (wren_p) wel <= 1'b1;
                if (wrdi_p) wel <= 1'b0;
                if (cmd == 8'h02 && phase == 2'd3) wel <= 1'b0;
                wren_p <= 1'b0; wrdi_p <= 1'b0;
            end
        end else if (rise) begin
            isr  <= inb;
            bitn <= bitn + 1'b1;
            osr  <= {osr[6:0], 1'b0};
            if (bitn == 3'd7) begin     // a whole byte
                case (phase)
                2'd0: begin
                    cmd <= inb;
                    phase <= 2'd1;
                    if (inb == 8'h06) wren_p <= 1'b1;
                    if (inb == 8'h04) wrdi_p <= 1'b1;
                    if (inb == 8'h05) osr <= {6'd0, wel, 1'b0};
                end
                2'd1: begin
                    adr <= {inb[ABITS-9:0], 8'd0};
                    phase <= 2'd2;
                end
                2'd2: begin
                    adr[7:0] <= inb;
                    phase <= 2'd3;
                    load <= cmd == 8'h03;
                end
                default: begin          // data
                    if (cmd == 8'h02 && wel) mem[adr] <= inb;
                    adr  <= adr + 1'b1;
                    load <= cmd == 8'h03;
                    if (cmd == 8'h03) reads <= reads + 1'b1;
                end
                endcase
                if (cmd == 8'h05 && phase != 2'd0) osr <= {6'd0, wel, 1'b0};
            end
        end
        // two clocks after the address changed, q holds mem[adr]
        if (load_d) osr <= q;
    end

    always @(posedge clk) load_d <= load;
endmodule

`default_nettype wire
