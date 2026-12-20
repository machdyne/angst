// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// tb_i2c: I2C target timing test (zufall_i2c with the frequency monitor's
// START/STOP timebase). Each case runs write/read transfers with:
//   TSYS  system clock period
//   TQ    SCL quarter period (symmetric SCL)
//   TSTA  START hold (SDA fall to SCL fall) and STOP setup
//   H     controller SDA change after its own SCL fall (UM10204 allows 0)
//   L     extra delay of SCL as seen by Zufall (slow falling edge: the
//         controller's SCL is already low while Zufall still sees it high)
// Cases that the datasheet rules allow must pass. One case outside the rules
// (H = 0 with L longer than the hold) must fail, to show that the test
// detects the problem.

`timescale 1ns/1ps
`default_nettype none

module tb_i2c;
    real TSYS = 20.0, TQ = 625.0, TSTA = 625.0, H = 625.0, L = 0.0;

    reg clk = 1'b0, rst_n = 1'b0;
    always #(TSYS / 2.0) clk = ~clk;

    reg scl = 1'b1, sda_c = 1'b1;
    reg scl_seen = 1'b1;
    always @(scl) scl_seen <= #(L) scl;

    wire sda_oe, wr;
    wire [2:0] waddr, raddr;
    wire [7:0] wdata;
    wire sda = sda_c & ~sda_oe;
    reg  [7:0] regs [0:7];
    wire htick;

    zufall_freqmon u_fm (
        .clk(clk), .rst_n(rst_n), .p1(1'b0), .p2(1'b0), .fwin(2'd0),
        .bad(), .done1(), .done2(), .htick(htick)
    );
    zufall_i2c #(.ADDR(7'h15), .AW(3), .HOLD(1)) dut (
        .clk(clk), .rst_n(rst_n), .scl(scl_seen), .sda(sda), .sda_oe(sda_oe),
        .wr(wr), .waddr(waddr), .wdata(wdata), .raddr(raddr), .rdata(regs[raddr]),
        .htick(htick)
    );
    always @(posedge clk) if (wr) regs[waddr] <= wdata;

    integer errs, i;

    // SDA changes H after SCL falls (within the low phase of 2 TQ)
    task sda_set(input v);
        begin #(H); sda_c = v; #(2.0 * TQ - H); end
    endtask
    task start;
        begin
            sda_c = 1'b1; #(TQ); scl = 1'b1; #(TSTA);
            sda_c = 1'b0; #(TSTA); scl = 1'b0;
        end
    endtask
    task stop;
        begin sda_set(1'b0); scl = 1'b1; #(TSTA); sda_c = 1'b1; #(TSTA); end
    endtask
    task wbyte(input [7:0] b, output ack);
        integer k;
        begin
            for (k = 7; k >= 0; k = k - 1) begin
                sda_set(b[k]); scl = 1'b1; #(2.0 * TQ); scl = 1'b0;
            end
            sda_set(1'b1); scl = 1'b1; #(TQ); ack = ~sda; #(TQ); scl = 1'b0;
        end
    endtask
    task rbyte(input last, output [7:0] b);
        integer k;
        begin
            for (k = 7; k >= 0; k = k - 1) begin
                sda_set(1'b1); scl = 1'b1; #(TQ); b[k] = sda; #(TQ); scl = 1'b0;
            end
            sda_set(last); scl = 1'b1; #(2.0 * TQ); scl = 1'b0;
        end
    endtask

    task run_case(input [8*48-1:0] name, input real tsys, input real tq,
                  input real tsta, input real h, input real l, input expect_ok);
        integer t, p, bad;
        reg a;
        reg [7:0] v;
        begin
            TSYS = tsys; TQ = tq; TSTA = tsta; H = h; L = l;
            bad = 0;
            rst_n = 1'b0; scl = 1'b1; sda_c = 1'b1;
            #(TSYS * 4.3); rst_n = 1'b1; #(TSYS * 20.0 + 4.0 * TQ);
            for (t = 0; t < 24; t = t + 1) begin
                #(TSYS * 0.173 * t);                 // vary the clock phase
                p = 3 + (t % 2);
                start; wbyte({7'h15, 1'b0}, a); if (!a) bad = bad + 1;
                wbyte(p, a);                       if (!a) bad = bad + 1;
                wbyte(8'h5A ^ t, a);               if (!a) bad = bad + 1;
                stop; #(4.0 * TQ);
                start; wbyte({7'h15, 1'b0}, a); wbyte(p, a);
                start; wbyte({7'h15, 1'b1}, a);    if (!a) bad = bad + 1;
                rbyte(1'b1, v); stop; #(4.0 * TQ);
                if (v !== (8'h5A ^ t)) bad = bad + 1;
            end
            if (expect_ok && bad != 0) begin
                errs = errs + 1;
                $display("FAIL  %0s: %0d errors", name, bad);
            end else if (!expect_ok && bad == 0) begin
                errs = errs + 1;
                $display("FAIL  %0s: expected errors, none seen", name);
            end else
                $display("ok    %0s%0s", name, expect_ok ? "" : " (fails as expected)");
        end
    endtask

    initial begin
        errs = 0;
        for (i = 0; i < 8; i = i + 1) regs[i] = 8'h00;
        //            name                                   TSYS     TQ      TSTA     H     L   ok
        run_case("50 MHz, 400 kHz, mid-low SDA",             20.0,   625.0,  625.0, 625.0,   0.0, 1);
        run_case("50 MHz, 400 kHz, H = 0, SCL seen 60 ns late", 20.0, 625.0, 600.0,   0.0,  60.0, 1);
        run_case("50 MHz, 400 kHz, H = 0, SCL 150 ns late", 20.0, 625.0, 600.0, 0.0, 150.0, 0);
        run_case("72 MHz, 400 kHz, H = 0, SCL seen 40 ns late", 13.9, 625.0, 600.0,   0.0,  40.0, 1);
        run_case("24 MHz, 400 kHz, H = 0, SCL seen 150 ns late", 41.7, 625.0, 600.0,  0.0, 150.0, 1);
        run_case("20 MHz, 400 kHz, START hold 12 clocks",    50.0,   625.0,  600.0,   0.0,  0.0, 1);
        run_case("8 MHz, 100 kHz, H = 0, SCL seen 400 ns late", 125.0, 2500.0, 4000.0, 0.0, 400.0, 1);
        run_case("1 MHz, 20 kHz, START hold 12 clocks",    1000.0, 12500.0, 12000.0, 0.0, 0.0, 1);
        if (errs == 0) $display("PASS: I2C timing");
        else           $display("FAIL: I2C timing, %0d case(s)", errs);
        $finish;
    end
endmodule

`default_nettype wire
