// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// tb_soc: Angst Einfall SoC with an SPI F-RAM model and an I2C master.
//
//   +TEST=boot     image in F-RAM (+IMG=<hex>): Sechs registers in the boot
//                  window, program results, sleep and F-RAM reads, the
//                  loader's debug access to a running program, echo service
//   +TEST=sram     no memory: program loaded into SRAM over I2C (+PRG=<hex>
//                  of 32-bit words), run with GO
//   +TEST=program  blank F-RAM programmed through the loader's SPI
//                  pass-through (+IMG=<hex>), CHECK, RUN
// Prints PASS or FAIL lines; ends with DONE.

`timescale 1ns/1ps

module tb_soc;
    parameter W      = 1;
    parameter ABYTES = 2;
    parameter MEM    = 1;               // 0: no SPI memory fitted
    parameter CDMODE = 0;               // C/D: 0 test bench (UART, PWM), 1 on the Sechs bus
    parameter ZUFALL = 0;
    parameter MEMMODEL = 0;             // 1: the gateware's block RAM F-RAM (2-byte addresses)               // 1: Zufall with simulated ring oscillators

    reg clk = 0, rst_n = 0;
    always #20 clk = ~clk;              // 25 MHz

    // ---------------- data ----------------
    reg [7:0]  img [0:32767];
    reg [31:0] prg [0:511];
    reg [1023:0] fname;
    reg [8*16-1:0] test;
    integer i, j, n, r0, r1;
    reg [7:0] v;
    reg [31:0] pc0, pc1, x;
    integer mem_reads = 0;
    reg [15:0] mem_cfg = 16'd0;         // SPI memory bytes 0x10, 0x11

    // ---------------- I2C bus ----------------
    reg  m_scl = 0, m_sda = 0;          // master drives low
    wire scl_oe, sda_oe;
    wire [1:0] cd_oe, cd_o, cd_pu, cd_pd;
    wire [1:0] cd_low = (CDMODE == 1) ? cd_oe & ~cd_o : 2'b00;
    wire scl = !(m_scl | scl_oe | cd_low[0]);
    wire sda = !(m_sda | sda_oe | cd_low[1]);

    // C/D on the test bench: chip driver, else test bench driver, else
    // pull-down, else high (pull-up or the bench's own weak pull-up)
    reg  [1:0] tb_en = 2'b00, tb_val = 2'b11;
    wire [1:0] cd_line;
    genvar gi;
    generate for (gi = 0; gi < 2; gi = gi + 1) begin : g_cd
        assign cd_line[gi] = cd_oe[gi] ? cd_o[gi] : tb_en[gi] ? tb_val[gi] :
                             cd_pd[gi] ? 1'b0 : 1'b1;
    end endgenerate
    wire [1:0] cd_in = (CDMODE == 1) ? {sda, scl} : cd_line;

    // Zufall ring oscillators (simulation models)
    wire zro1, zro2;
    generate if (ZUFALL) begin : g_ro
        zufall_ro #(.STAGES(5), .STAGE_PS(1000), .JITTER_PS(1500), .SEED(11)) u_ro1 (.en(1'b1), .osc(zro1));
        zufall_ro #(.STAGES(7), .STAGE_PS(1000), .JITTER_PS(1500), .SEED(23)) u_ro2 (.en(1'b1), .osc(zro2));
    end else begin : g_noro
        assign zro1 = 1'b0; assign zro2 = 1'b0;
    end endgenerate

    // ---------------- SPI memory ----------------
    wire mcs_n, msck, mosi;
    wire miso_w;
    pullup (miso_w);

    generate if (MEM && MEMMODEL == 1) begin : g_mem    // the gateware's block RAM F-RAM
        einfall_spimem #(.ABITS(15)) u_mem (
            .clk(clk), .cs_n(mcs_n), .sck(msck), .si(mosi), .so(miso_w));
        integer k;
        initial begin
            #100;
            if (test != "program") for (k = 0; k < 32768; k = k + 1) u_mem.mem[k] = img[k];
        end
        always @(posedge clk) mem_reads = u_mem.reads;
        always @(posedge clk) mem_cfg <= {u_mem.mem[16], u_mem.mem[17]};
    end else if (MEM) begin : g_mem2
        spi_mem #(.ABYTES(ABYTES), .SIZE(32768)) u_mem (
            .cs_n(mcs_n), .sck(msck), .si(mosi), .so(miso_w));
        integer k;
        initial begin
            #100;
            if (test != "program") for (k = 0; k < 32768; k = k + 1) u_mem.mem[k] = img[k];
        end
        always @(u_mem.reads) mem_reads = u_mem.reads;
        always @(posedge clk) mem_cfg <= {u_mem.mem[16], u_mem.mem[17]};
    end endgenerate


    einfall_soc #(.W(W), .BOOTWIN_LOG2(14), .XTIMEOUT_LOG2(16), .ZUFALL(ZUFALL),
                  .ZDIV_BITS(7), .ZLOW_BITS(4)) dut (
        .clk(clk), .rst_n(rst_n),
        .scl_i(scl), .sda_i(sda), .scl_oe(scl_oe), .sda_oe(sda_oe),
        .mcs_n(mcs_n), .msck(msck), .mosi(mosi), .miso(miso_w),
        .cd_oe(cd_oe), .cd_o(cd_o), .cd_pu(cd_pu), .cd_pd(cd_pd), .cd_i(cd_in),
        .zro1(zro1), .zro2(zro2)
    );

    // ---------------- I2C master ----------------
    localparam HALF = 31;               // clocks per half bit: ~400 kHz
    task hw; input integer n; begin repeat (n) @(posedge clk); end endtask
    task scl_up; begin m_scl = 0; hw(2); while (!scl) @(posedge clk); end endtask

    task i_start; begin
        m_sda = 0; hw(HALF); scl_up; hw(HALF);
        m_sda = 1; hw(HALF); m_scl = 1; hw(HALF);
    end endtask
    task i_stop; begin
        m_sda = 1; hw(HALF); scl_up; hw(HALF); m_sda = 0; hw(HALF);
    end endtask
    task i_wbyte; input [7:0] b; output ack; integer k; begin
        for (k = 7; k >= 0; k = k - 1) begin
            m_sda = !b[k]; hw(HALF); scl_up; hw(HALF); m_scl = 1;
        end
        m_sda = 0; hw(HALF); scl_up; hw(HALF / 2); ack = !sda; hw(HALF / 2); m_scl = 1;
    end endtask
    task i_rbyte; input last; output [7:0] b; integer k; begin
        m_sda = 0;
        for (k = 7; k >= 0; k = k - 1) begin
            hw(HALF); scl_up; hw(HALF / 2); b[k] = sda; hw(HALF / 2); m_scl = 1;
        end
        m_sda = !last; hw(HALF); scl_up; hw(HALF); m_scl = 1; m_sda = 0;
    end endtask

    reg [7:0] buf8 [0:255];
    reg       a;
    integer   errors = 0;

    task sx_write; input [6:0] ad; input [7:0] r; input integer n; integer k; begin
        i_start; i_wbyte({ad, 1'b0}, a);
        if (!a) begin $display("FAIL: no ACK from 0x%02x", ad); errors = errors + 1; end
        i_wbyte(r, a);
        for (k = 0; k < n; k = k + 1) i_wbyte(buf8[k], a);
        i_stop;
    end endtask
    task sx_read; input [6:0] ad; input [7:0] r; input integer n; integer k; begin
        i_start; i_wbyte({ad, 1'b0}, a);
        if (!a) begin $display("FAIL: no ACK from 0x%02x", ad); errors = errors + 1; end
        i_wbyte(r, a);
        i_start; i_wbyte({ad, 1'b1}, a);
        for (k = 0; k < n; k = k + 1) i_rbyte(k == n - 1, buf8[k]);
        i_stop;
    end endtask
    task sx_w1; input [7:0] r; input [7:0] v; begin buf8[0] = v; sx_write(7'h0C, r, 1); end endtask
    function [7:0] rd1_dummy; input x; rd1_dummy = 0; endfunction
    task sx_r1; input [7:0] r; output [7:0] v; begin sx_read(7'h0C, r, 1); v = buf8[0]; end endtask
    task check; input [255:0] what; input [31:0] got, want; begin
        if (got !== want) begin
            $display("FAIL: %0s: got %h, want %h", what, got, want); errors = errors + 1;
        end else $display("ok:   %0s = %h", what, got);
    end endtask

    // wait for the program's marker (register 0x80 = 0xA5)
    // UART on C (to the chip) and D (from the chip), cpb clocks per bit
    task u_send; input [7:0] c; input integer cpb; integer k; begin
        tb_en[0] = 1'b1;
        tb_val[0] = 1'b0; hw(cpb);
        for (k = 0; k < 8; k = k + 1) begin tb_val[0] = c[k]; hw(cpb); end
        tb_val[0] = 1'b1; hw(cpb);
    end endtask
    task u_recv; input integer cpb; output [7:0] c; integer k, t; begin
        t = 0;
        while (cd_line[1] && t < 2000000) begin @(posedge clk); t = t + 1; end
        hw(cpb / 2);
        for (k = 0; k < 8; k = k + 1) begin hw(cpb); c[k] = cd_line[1]; end
        hw(cpb);
        if (!cd_line[1]) begin $display("FAIL: UART stop bit"); errors = errors + 1; end
    end endtask
    task u_echo; input [7:0] c; input integer cpb; reg [7:0] r; begin
        fork
            u_send(c, cpb);
            u_recv(cpb, r);
        join
        check("UART echo", r, c + 8'd1);
    end endtask
    // UART monitor on D: every byte the chip sends, at ucpb clocks per bit
    reg  [7:0] urx [0:8191];
    // console rate: 115200 Bd; 57600 at W = 1, where code executing from the
    // SPI memory cannot take more than about one byte per 2600 clocks
    integer    urx_n = 0, u_mark = 0, ucpb = (W == 1) ? 434 : 217;
    always begin : u_mon
        reg [7:0] c; integer k;
        @(negedge cd_line[1]);
        if (cd_oe[1]) begin
            repeat (ucpb / 2) @(posedge clk);
            if (!cd_line[1]) begin
                for (k = 0; k < 8; k = k + 1) begin repeat (ucpb) @(posedge clk); c[k] = cd_line[1]; end
                repeat (ucpb) @(posedge clk);
                urx[urx_n] = c; urx_n = urx_n + 1;
            end
        end
    end
    task u_sendstr; input [8*40-1:0] str; input integer len; integer k; begin
        for (k = len - 1; k >= 0; k = k - 1) u_send(str[8*k +: 8], ucpb);
    end endtask
    // wait for str in the chip's UART output after the last match
    task u_expect; input [8*40-1:0] str; input integer len; input integer tmo;
        integer t, m, p; begin
        m = 0; p = u_mark; t = 0;
        while (m < len && t < tmo) begin
            if (p < urx_n) begin
                if (urx[p] == str[8*(len-1-m) +: 8]) m = m + 1;
                else m = (urx[p] == str[8*(len-1) +: 8]) ? 1 : 0;
                p = p + 1;
            end else begin @(posedge clk); t = t + 1; end
        end
        u_mark = p;
        if (m < len) begin $display("FAIL: UART output \"%0s\" not seen", str); errors = errors + 1; end
        else $display("ok:   UART \"%0s\"", str);
    end endtask
    task u_dump; integer k; begin
        $write("info: UART output: ");
        for (k = 0; k < urx_n; k = k + 1)
            if (urx[k] >= 8'h20 && urx[k] < 8'h7F) $write("%c", urx[k]); else $write("<%h>", urx[k]);
        $write("\n");
    end endtask

    // poll Sechs STATUS bits 2:1 (running, halted) for want
    task wait_status; input [7:0] want; input [255:0] what; integer t; reg [7:0] v; begin
        v = 0; t = 0;
        while ((v & 8'h06) != want && t < 60) begin hw(100000); sx_r1(8'h04, v); t = t + 1; end
        check(what, v & 8'h06, want);
    end endtask

    // wait until the program reports phase p in register 0x84
    task wait_phase; input [7:0] p; integer t; reg [7:0] v; begin
        v = 0; t = 0;
        while (v != p && t < 400) begin hw(2000); sx_r1(8'h84, v); t = t + 1; end
        if (v != p) begin $display("FAIL: phase %0d not reached", p); errors = errors + 1; end
    end endtask
    // duty of a C/D line over n clocks, in 1/1000
    task duty; input integer pin, n; output integer d; integer k, h; begin
        h = 0;
        for (k = 0; k < n; k = k + 1) begin @(posedge clk); h = h + cd_line[pin]; end
        d = h * 1000 / n;
    end endtask

    task wait_marker; integer t; reg [7:0] v; begin
        v = 0; t = 0;
        hw(20000);                      // reads restart the boot window
        while (v != 8'hA5 && t < 400) begin hw(2000); sx_r1(8'h80, v); t = t + 1; end
        if (v != 8'hA5) begin $display("FAIL: program did not finish"); errors = errors + 1; end
    end endtask

    // loader helpers
    task l_cmd; input [7:0] c; begin sx_w1(8'h80, c); end endtask
    task l_adr; input [31:0] ad; begin
        buf8[0] = ad[7:0]; buf8[1] = ad[15:8]; buf8[2] = ad[23:16]; buf8[3] = ad[31:24];
        sx_write(7'h0C, 8'h82, 4);
    end endtask
    task l_reg_rd; input [4:0] slot; output [31:0] v; begin
        sx_w1(8'h8C, {3'b000, slot}); l_cmd(8'h01);
        sx_read(7'h0C, 8'h88, 4); v = {buf8[3], buf8[2], buf8[1], buf8[0]};
    end endtask
    task l_reg_wr; input [4:0] slot; input [31:0] v; begin
        sx_w1(8'h8C, {3'b000, slot});
        buf8[0] = v[7:0]; buf8[1] = v[15:8]; buf8[2] = v[23:16]; buf8[3] = v[31:24];
        sx_write(7'h0C, 8'h88, 4);
        l_cmd(8'h02);
    end endtask

    // echo service: write 0x90, the program answers in 0x91
    task echo; input [7:0] x; reg [7:0] v; integer t; begin
        sx_w1(8'h91, 8'h00);
        sx_w1(8'h90, x);
        v = 0; t = 0;
        while (v != x + 8'd1 && t < 100) begin hw(1000); sx_r1(8'h91, v); t = t + 1; end
        check("echo", v, x + 8'd1);
    end endtask

    initial begin
        if (!$value$plusargs("TEST=%s", test)) test = "boot";
        for (i = 0; i < 32768; i = i + 1) img[i] = 8'hFF;
        if ($value$plusargs("IMG=%s", fname)) $readmemh(fname, img);
        if ($value$plusargs("PRG=%s", fname)) $readmemh(fname, prg);
        #200 rst_n = 1;

        if (test == "boot") begin
            // ---- the boot window ----
            hw(200);
            sx_read(7'h0C, 8'h00, 7);
            check("SIG0", buf8[0], "S");
            check("SIG1", buf8[1], "6");
            check("VER", buf8[2], 8'h05);
            check("CAPS bit 7", buf8[3] & 8'h80, 8'h80);
            check("STATUS in the boot window", buf8[4] & 8'h07, 8'h01);
            sx_read(7'h0C, 8'h09, 8);
            check("INFO", {buf8[0], buf8[1], buf8[2], buf8[3]}, "fw=n");
            // ---- program ----
            wait_marker;
            sx_r1(8'h81, v); check("program self-checks failed", v, 8'd0);
            sx_read(7'h0C, 8'h82, 2);
            $display("info: SPI bytes read during a 200-tick sleep: %0d", buf8[0]);
            sx_r1(8'h04, v); check("STATUS running", v & 8'h07, 8'h04);
            echo(8'h41);
            // ---- F-RAM is not read while the program sleeps ----
            r0 = mem_reads; hw(100000); r1 = mem_reads;
            check("F-RAM reads while asleep", r1 - r0, 0);
            // ---- loader: debug a running program ----
            sx_w1(8'h07, 8'h06);                // PROGRAM
            sx_r1(8'h04, v); check("STATUS halted", v & 8'h06, 8'h02);
            sx_r1(8'h81, v); check("LSTAT CPU halted", v & 8'h04, 8'h04);
            l_reg_rd(5'd31, pc0);
            $display("info: halted at PC %h", pc0);
            check("PC in XIP", pc0[31:24], 8'h20);
            l_cmd(8'h03);                       // STEP
            l_reg_rd(5'd31, pc1);
            if (pc1 == pc0) begin $display("FAIL: STEP did not move the PC"); errors = errors + 1; end
            else $display("ok:   STEP %h -> %h", pc0, pc1);
            l_reg_rd(5'd2, x);
            check("sp in SRAM", x[31:11], 21'd0);
            // loader reads SYS.ID in word mode
            sx_w1(8'h8D, 8'h01); l_adr(32'h4000_0000);
            sx_read(7'h0C, 8'h86, 4);
            check("loader reads SYS.ID", {buf8[3], buf8[2], buf8[1], buf8[0]}, 32'h4541534C);
            sx_w1(8'h8D, 8'h00);
            l_cmd(8'h04);                       // GO
            echo(8'h10);
            // ---- RUN restarts the program ----
            sx_w1(8'h80, 8'h00);
            sx_w1(8'h07, 8'h01);                // HALT
            sx_w1(8'h07, 8'h02);                // RUN
            wait_marker;
            echo(8'h7E);
        end else if (test == "cd") begin
            hw(1000);
            u_send(8'h0D, 434);                 // console wake, 57600 Bd, in the boot window
            tb_en[0] = 1'b0;
            hw(20000);
            wait_phase(8'd1);
            duty(0, 8192, r0); duty(1, 8192, r1);
            $display("info: PWM duty C %0d, D %0d (1/1000)", r0, r1);
            if (r0 < 245 || r0 > 255 || r1 < 745 || r1 > 755) begin
                $display("FAIL: PWM duty"); errors = errors + 1;
            end
            sx_w1(8'h88, 8'd1);
            wait_phase(8'd2);
            u_echo(8'h41, 434);
            u_echo(8'h55, 400);                 // new rate: measured
            u_echo(8'h42, 400);                 // even: kept
            wait_marker;
            sx_r1(8'h81, v); check("program self-checks failed", v, 8'd0);
            sx_r1(8'h82, v); if (v) $display("info: first failed check %0d", v);
            // watchdog: 2^20 clocks without a kick
            v = 0; i = 0;
            while (v != 8'hAA && i < 40) begin hw(50000); sx_r1(8'h8F, v); i = i + 1; end
            check("restart after the watchdog reset", v, 8'hAA);
        end else if (test == "basic") begin
            // Machdyne BASIC: UART console woken in the boot window
            hw(1000);
            u_send(8'h0D, ucpb);
            u_expect("///", 3, 3000000);
            u_sendstr("10 PRINT 6*7\015", 13);
            u_sendstr("RUN\015", 4);
            u_expect("42", 2, 3000000);
            u_sendstr("10 REG 3,9\015", 11);
            u_sendstr("20 PRINT REG(4)+1\015", 18);
            sx_w1(8'h84, 8'd99);                // REG 4 from the master
            u_sendstr("RUN\015", 4);
            u_expect("100", 3, 3000000);
            sx_r1(8'h83, v); check("REG 3 seen by the master", v, 8'd9);
            // INFO through the firmware
            sx_read(7'h0C, 8'h09, 8);
            check("INFO from firmware", {buf8[0], buf8[1], buf8[2], buf8[3]}, "fw=M");
            // files on the F-RAM after the image
            u_sendstr("FORMAT YES\015", 11);
            u_sendstr("SAVE T.BAS\015", 11);
            u_sendstr("NEW\015", 4);
            u_sendstr("LOAD T.BAS\015", 11);
            u_sendstr("LIST\015", 5);
            u_expect("20 PRINT REG(4) + 1", 19, 20000000);
            // the I2C console: LIST typed into CDATA, output read back
            for (i = 0; i < 5; i = i + 1) buf8[i] = "LIST\015" >> (8 * (4 - i));
            sx_write(7'h0C, 8'h1A, 5);
            // wait until the output stops growing
            v = 0; r0 = 255; i = 0;
            while (v != r0 && i < 50) begin r0 = v; hw(100000); sx_r1(8'h19, v); i = i + 1; end
            $display("info: I2C console: %0d bytes waiting", v);
            n = v;
            sx_read(7'h0C, 8'h1A, n);
            j = 0;
            for (i = 0; i + 1 < n; i = i + 1) if (buf8[i] == "1" && buf8[i+1] == "0") j = 1;
            check("I2C console LIST output", j, 1);
            // SOFTCTL: HALT stops the BASIC program, the CPU keeps running
            u_sendstr("30 GOTO 30\015", 11);
            u_sendstr("RUN\015", 4);
            wait_status(8'h04, "STATUS running");
            sx_w1(8'h07, 8'h01);                // HALT
            wait_status(8'h02, "STATUS halted by firmware");
            sx_w1(8'h07, 8'h02);                // RUN: the program again
            wait_status(8'h04, "STATUS running again");
            sx_w1(8'h07, 8'h01);
            hw(300000);
            u_sendstr("LIST\015", 5);
            u_expect("30 GOTO 30", 10, 20000000);   // the console still answers
            // a new address, made persistent by the firmware
            buf8[0] = 8'h22; buf8[1] = 8'hDD;
            sx_write(7'h0C, 8'h08, 2);
            // (console output also waits for the I2C console, which nobody
            // reads now: until it gives up, about 0.5 s, the address may wait)
            i = 0;
            while (mem_cfg != 16'h22DD && i < 250) begin hw(100000); i = i + 1; end
            check("address stored in the configuration block",
                  mem_cfg, 16'h22DD);
            u_dump;
        end else if (test == "i2cm" || test == "zuf") begin
            if (test == "i2cm") hw(300000);     // stay off the bus while the chip is master
            wait_marker;
            sx_r1(8'h81, v); check("program self-checks failed", v, 8'd0);
            sx_r1(8'h82, v); if (v) $display("info: first failed check %0d", v);
        end else if (test == "sram") begin
            hw(20000);                          // boot window over
            sx_r1(8'h04, v); check("STATUS: no program", v & 8'h07, 8'h00);
            sx_r1(8'h06, v); check("FAULT", v, 8'h00);
            sx_w1(8'h07, 8'h06);                // PROGRAM
            sx_w1(8'h8D, 8'h01);                // word mode
            l_adr(32'h0);
            n = 0; while (n < 480 && prg[n] !== 32'hxxxxxxxx) n = n + 1;
            for (i = 0; i < n; i = i + 32) begin
                j = (n - i > 32) ? 32 : n - i;
                for (r0 = 0; r0 < j; r0 = r0 + 1) begin
                    buf8[r0*4] = prg[i+r0][7:0];   buf8[r0*4+1] = prg[i+r0][15:8];
                    buf8[r0*4+2] = prg[i+r0][23:16]; buf8[r0*4+3] = prg[i+r0][31:24];
                end
                sx_write(7'h0C, 8'h86, j * 4);
            end
            $display("info: loaded %0d words into SRAM", n);
            l_adr(32'h0);                       // read back the first word
            sx_read(7'h0C, 8'h86, 4);
            check("SRAM read back", {buf8[3], buf8[2], buf8[1], buf8[0]}, prg[0]);
            sx_w1(8'h8D, 8'h00);
            l_reg_wr(5'd31, 32'h0);             // PC = 0
            l_cmd(8'h04);                       // GO
            wait_marker;
            sx_r1(8'h81, v); check("program self-checks failed", v, 8'd0);
            echo(8'h22);
        end else if (test == "program") begin
            hw(20000);
            sx_r1(8'h04, v); check("STATUS: blank memory", v & 8'h07, 8'h00);
            sx_w1(8'h07, 8'h06);                // PROGRAM
            n = 32768; while (n > 0 && img[n-1] == 8'hFF) n = n - 1;
            for (i = 0; i < n; i = i + 32) begin
                l_cmd(8'h05); sx_w1(8'h87, 8'h06); l_cmd(8'h06);     // WREN
                l_cmd(8'h05);
                buf8[0] = 8'h02; buf8[1] = i >> 8; buf8[2] = i & 255;
                for (j = 0; j < 32; j = j + 1) buf8[3 + j] = img[i + j];
                sx_write(7'h0C, 8'h87, 35);
                l_cmd(8'h06);
            end
            $display("info: programmed %0d bytes through the loader", n);
            l_cmd(8'h07);                       // CHECK
            sx_r1(8'h81, v); check("LSTAT image valid", v & 8'h30, 8'h30);
            sx_w1(8'h07, 8'h02);                // RUN
            wait_marker;
            sx_r1(8'h81, v); check("program self-checks failed", v, 8'd0);
            echo(8'h55);
        end

        if (errors == 0) $display("PASS: %0s", test);
        else $display("FAIL: %0s, %0d errors", test, errors);
        $display("DONE");
        $finish;
    end

    initial begin
        #(64'd4_000_000_000);
        $display("FAIL: timeout");
        $display("DONE");
        $finish;
    end
endmodule
