// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// tb_ml1: the Mozart ML1 top with Machdyne BASIC in its block RAM F-RAM:
// console wake on UART0, a program line, RUN. Prints PASS or FAIL.

`timescale 1ns/1ps

module tb_ml1;
    parameter W = 4;
    reg clk48 = 0;
    always #10.4167 clk48 = ~clk48;

    reg  rx = 1'b1;                     // to the FPGA
    wire tx, led;
    wire sd_sck, sd_mosi;
    pullup (sd_sck);
    pullup (sd_mosi);

    einfall_ml1 #(.W(W), .INIT("build/ml1/image.hex"), .BOOTWIN_LOG2(16)) dut (
        .CLK_48(clk48), .LED_B(led), .UART0_RX(rx), .UART0_TX(tx),
        .SD_SCK(sd_sck), .SD_MOSI(sd_mosi), .PROGRAMN()
    );

    localparam real BIT = 1.0e9 / 115200.0;
    task send; input [7:0] c; integer k; begin
        rx = 0; #(BIT);
        for (k = 0; k < 8; k = k + 1) begin rx = c[k]; #(BIT); end
        rx = 1; #(BIT);
    end endtask
    task sends; input [8*24-1:0] s; input integer n; integer k; begin
        for (k = n - 1; k >= 0; k = k - 1) send(s[8*k +: 8]);
    end endtask

    // receiver: collect everything the chip sends
    reg [8*256-1:0] out = 0;
    integer nout = 0;
    always begin : rcv
        reg [7:0] c; integer k;
        @(negedge tx);
        #(BIT * 1.5);
        for (k = 0; k < 8; k = k + 1) begin c[k] = tx; #(BIT); end
        out = {out[8*255-1:0], c};
        nout = nout + 1;
    end

    // is the string p (n characters) in the output?
    function has; input [8*256-1:0] o; input [8*8-1:0] p; input integer n;
        integer i, j, m; begin
        has = 0;
        for (i = 0; i + n <= nout && i + n <= 256; i = i + 1) begin
            m = 1;
            for (j = 0; j < n; j = j + 1)
                if (o[8*(i + n - 1 - j) +: 8] != p[8*(n - 1 - j) +: 8]) m = 0;
            if (m) has = 1;
        end
    end endfunction

    integer t;
    initial begin
        #4_000_000;                     // reset and boot window
        send(8'h0D);                    // console wake, in the boot window
        t = 0;                          // the image check takes a while
        while (t < 400 && !has(out, "///", 3)) begin #100_000; t = t + 1; end
        sends("10 PRINT 6*7\015", 13);
        sends("RUN\015", 4);
        t = 0;
        while (t < 400 && !has(out, "42", 2)) begin #100_000; t = t + 1; end
        if (has(out, "42", 2) && has(out, "///", 3)) $display("PASS: Mozart ML1 top, BASIC printed 42");
        else $display("FAIL: output %0d bytes", nout);
        for (t = nout - 1; t >= 0; t = t - 1)
            if (out[8*t +: 8] >= 8'h20) $write("%c", out[8*t +: 8]); else $write("<%h>", out[8*t +: 8]);
        $write("\n");
        $finish;
    end
endmodule
