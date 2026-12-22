// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// spi_mem: behavioural SPI F-RAM for the Einfall test bench (mode 0).
// Commands READ 03, WRITE 02, WREN 06, WRDI 04, RDSR 05. ABYTES address
// bytes (1: address bit 8 in bit 3 of the command, as 4-Kbit parts).
// Counts reads per byte, for checking F-RAM wear behaviour.

`timescale 1ns/1ps

module spi_mem #(
    parameter ABYTES = 2,
    parameter SIZE   = 32768
) (
    input  wire cs_n,
    input  wire sck,
    input  wire si,
    output wire so
);
    reg [7:0]  mem [0:SIZE-1];
    integer    rcnt [0:SIZE-1];
    integer    reads;                   // data bytes read in total
    reg [7:0]  sr, cmd, out;
    integer    nbit, nbyte, adr, i;
    reg        wel, drive;

    assign so = (!cs_n && drive) ? out[7] : 1'bz;

    initial begin
        for (i = 0; i < SIZE; i = i + 1) begin mem[i] = 8'hFF; rcnt[i] = 0; end
        reads = 0; wel = 0; drive = 0;
    end

    task load;                          // from a hex file of bytes
        input [1023:0] fname;
        begin $readmemh(fname, mem); end
    endtask

    always @(negedge cs_n) begin
        nbit = 0; nbyte = 0; drive = 0; adr = 0;
    end

    always @(posedge cs_n) begin
        drive = 0;
        if (cmd == 8'h02 && nbyte > ABYTES) wel = 0;
    end

    always @(posedge sck) if (!cs_n) begin
        sr = {sr[6:0], si};
        nbit = nbit + 1;
        if (nbit == 8) begin
            nbit = 0;
            if (nbyte == 0) begin
                cmd = sr;
                adr = 0;
                case (sr & (ABYTES == 1 ? 8'hF7 : 8'hFF))
                8'h06: wel = 1;
                8'h04: wel = 0;
                default: ;
                endcase
            end else if (nbyte <= ABYTES) begin
                if (ABYTES == 1) adr = (cmd[3] ? 256 : 0) + sr;
                else adr = (adr << 8) | sr;
                if (nbyte == ABYTES) adr = adr % SIZE;
            end else if ((cmd & (ABYTES == 1 ? 8'hF7 : 8'hFF)) == 8'h02 && wel) begin
                mem[adr] = sr;
                adr = (adr + 1) % SIZE;
            end
            nbyte = nbyte + 1;
        end
    end

    // output on the falling edge
    always @(negedge sck) if (!cs_n) begin
        if (nbit == 0) begin            // a byte boundary
            if ((cmd & (ABYTES == 1 ? 8'hF7 : 8'hFF)) == 8'h03 && nbyte > ABYTES) begin
                out = mem[adr];
                rcnt[adr] = rcnt[adr] + 1;
                reads = reads + 1;
                adr = (adr + 1) % SIZE;
                drive = 1;
            end else if (cmd == 8'h05 && nbyte >= 1) begin
                out = {6'd0, wel, 1'b0};
                drive = 1;
            end
        end else
            out = {out[6:0], 1'b0};
    end
endmodule
