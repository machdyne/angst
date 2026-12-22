// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// tb_nudel: Nudel core with a memory model, for comparison with the
// reference model (tools/nudel_iss.py).
//
// Memory map (same as the reference model):
//   0x0000_0000  RAM, MEM_KB kilobytes, loaded from +HEX=<file> (32-bit words)
//   0xFFFF_FFE0  write: interrupt lines (bit 0 MSIP, 1 MTIP, 2 MEIP)
//   0xFFFF_FFF0  write: end of test
//   0xFFFF_FFF8  write: failed check in the test program (counted)
//   anything else: bus error
// Both buses insert random wait states (+SEED=<n>, +WAIT=<0..3> = maximum).
//
// Plusargs: +CEDIV=<n>    CPU clock enable every n cycles (default 1)
//           +TRACE=<file>  PC of every fetched instruction
//           +SIG=<file> +SIG_BEGIN=<hex> +SIG_END=<hex>  signature dump
//           +REGS=<file>   x1..x15 at the end
//           +MAXCYC=<n>    cycle limit (default 20,000,000)
// Define DEBUG_TEST to run the debug-port test instead (see below).

`timescale 1ns/1ps
`default_nettype none

module tb_nudel;
    parameter W      = 1;
    parameter MEM_KB = 8192;
    localparam N     = 32 / W;
    localparam WORDS = MEM_KB * 256;

    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    // CPU clock enable: 1 every CEDIV cycles (+CEDIV=<n>, default 1)
    integer cediv = 1, cecnt = 0;
    reg     ce = 1'b1;
    always @(posedge clk) begin
        cecnt <= (cecnt + 1 >= cediv) ? 0 : cecnt + 1;
        ce    <= (cecnt + 1 >= cediv);
    end

    wire        ibus_req, ibus_cont, dbus_req, dbus_we;
    wire [31:0] ibus_adr, dbus_adr, dbus_wdata;
    wire [3:0]  dbus_be;
    reg         ibus_ack = 0, ibus_err = 0, dbus_ack = 0, dbus_err = 0;
    reg  [15:0] ibus_rdata = 0;
    reg  [31:0] dbus_rdata = 0;
    reg  [2:0]  irq = 0;
    wire        sleep, dbg_halted, dbg_ack, retire;
    reg         dbg_halt = 0, dbg_step = 0, dbg_req = 0, dbg_we = 0, dbg_pc = 0;
    reg  [4:0]  dbg_slot = 0;
    reg  [31:0] dbg_wdata = 0;
    wire [31:0] dbg_rdata;

    nudel_core #(.W(W)) dut (
        .clk(clk), .rst_n(rst_n), .ce(ce),
        .ibus_req(ibus_req), .ibus_adr(ibus_adr), .ibus_cont(ibus_cont),
        .ibus_ack(ibus_ack), .ibus_err(ibus_err), .ibus_rdata(ibus_rdata),
        .dbus_req(dbus_req), .dbus_we(dbus_we), .dbus_adr(dbus_adr), .dbus_be(dbus_be),
        .dbus_wdata(dbus_wdata), .dbus_ack(dbus_ack), .dbus_err(dbus_err),
        .dbus_rdata(dbus_rdata),
        .irq_ext(irq[2]), .irq_timer(irq[1]), .irq_soft(irq[0]), .sleep(sleep),
        .dbg_halt(dbg_halt), .dbg_halted(dbg_halted), .dbg_step(dbg_step),
        .dbg_req(dbg_req), .dbg_we(dbg_we), .dbg_pc(dbg_pc), .dbg_slot(dbg_slot),
        .dbg_wdata(dbg_wdata), .dbg_rdata(dbg_rdata), .dbg_ack(dbg_ack),
        .retire(retire)
    );

    reg [31:0] mem [0:WORDS-1];
    reg [1023:0] fname;
    integer asserts = 0;
    integer seed = 1, maxwait = 2, maxcyc = 20000000, cyc = 0, ftrace = 0;
    integer i, d, f;
    reg [31:0] sig_b, sig_e, v;
    reg        done = 0;

    // ---------------- instruction bus ----------------
    reg [31:0] last_ia;
    reg [31:0] ia;
    integer    iwait = 0;
    always @(posedge clk) begin
        // a response is held until the core samples it (ce = 1)
        if (ce) begin
            ibus_ack <= 1'b0;
            ibus_err <= 1'b0;
        end
        if (ibus_req && !ibus_ack && !ibus_err) begin
            if (iwait > 0) iwait = iwait - 1;
            else begin
                ia = ibus_cont ? last_ia + 2 : ibus_adr;
                last_ia <= ia;
                if (ia < MEM_KB * 1024) begin
                    v = mem[ia[31:2]];
                    ibus_rdata <= ia[1] ? v[31:16] : v[15:0];
                    ibus_ack   <= 1'b1;
                end else
                    ibus_err <= 1'b1;
                iwait = maxwait ? ($unsigned($random(seed)) % (maxwait + 1)) : 0;
            end
        end
    end

    // ---------------- data bus ----------------
    integer dwait = 0;
    always @(posedge clk) begin
        if (ce) begin
            dbus_ack <= 1'b0;
            dbus_err <= 1'b0;
        end
        if (dbus_req && !dbus_ack && !dbus_err) begin
            if (dwait > 0) dwait = dwait - 1;
            else begin
                if (dbus_adr < MEM_KB * 1024) begin
                    if (dbus_we) begin
                        v = mem[dbus_adr[31:2]];
                        if (dbus_be[0]) v[7:0]   = dbus_wdata[7:0];
                        if (dbus_be[1]) v[15:8]  = dbus_wdata[15:8];
                        if (dbus_be[2]) v[23:16] = dbus_wdata[23:16];
                        if (dbus_be[3]) v[31:24] = dbus_wdata[31:24];
                        mem[dbus_adr[31:2]] <= v;
                    end else
                        dbus_rdata <= mem[dbus_adr[31:2]];
                    dbus_ack <= 1'b1;
                end else if (dbus_we && dbus_adr == 32'hFFFF_FFE0 && dbus_be == 4'hF) begin
                    irq      <= dbus_wdata[2:0];
                    dbus_ack <= 1'b1;
                end else if (dbus_we && dbus_adr == 32'hFFFF_FFF8 && dbus_be == 4'hF) begin
                    asserts  = asserts + 1;
                    dbus_ack <= 1'b1;
                end else if (dbus_we && dbus_adr == 32'hFFFF_FFF0 && dbus_be == 4'hF) begin
                    dbus_ack <= 1'b1;
                    done     <= 1'b1;
                end else
                    dbus_err <= 1'b1;
                dwait = maxwait ? ($unsigned($random(seed)) % (maxwait + 1)) : 0;
            end
        end
    end

    // ---------------- trace ----------------
    reg [3:0] st_d = 0;
    always @(posedge clk) begin
        cyc  <= cyc + 1;
        st_d <= dut.state;
        if (ftrace && dut.state == 4'd2 && st_d != 4'd2)      // S_F0 entered
            $fdisplay(ftrace, "%08x", dut.pc);
        if (cyc > maxcyc) begin
            $display("FAIL: cycle limit, pc %08x", dut.pc);
            $finish;
        end
    end

    function [31:0] rf;              // register-file slot as a 32-bit value
        input integer slot;
        integer q;
        begin
            rf = 0;
            for (q = 0; q < N; q = q + 1)
                rf[q * W +: W] = dut.u_rf.mem[slot * N + q];
        end
    endfunction

`ifdef DEBUG_TEST
    // ---------------- debug-port test ----------------
    // Program (test/dbg.S): counts x5 up in a loop. Halt, read and write
    // registers and the PC, single-step, resume.
    integer errs = 0;
    task dbg;
        input we, pcsel; input [4:0] slot; input [31:0] wdata; output [31:0] rdata;
        begin
            @(negedge clk);
            dbg_req = 1; dbg_we = we; dbg_pc = pcsel; dbg_slot = slot; dbg_wdata = wdata;
            @(negedge clk);
            dbg_req = 0;
            while (!dbg_ack) @(negedge clk);
            rdata = dbg_rdata;
            @(negedge clk);
        end
    endtask
    task stepi;
        begin
            @(negedge clk); dbg_step = 1; @(negedge clk); dbg_step = 0;
            while (!dbg_halted) @(negedge clk);
        end
    endtask
    reg [31:0] a, b, p;
    initial begin
        if ($value$plusargs("HEX=%s", fname)) $readmemh(fname, mem);
        dbg_halt = 1;
        #20 rst_n = 1;
        // halted from reset: set PC and x5 through the port
        while (!dbg_halted) @(negedge clk);
        dbg(1, 1, 0, 32'h0000_0000, a);
        dbg(1, 0, 5, 32'd1000, a);
        dbg(0, 0, 5, 0, a);
        if (a !== 32'd1000) begin $display("FAIL: x5 readback %0d", a); errs = errs + 1; end
        // mscratch slot write/read
        dbg(1, 0, 16, 32'hCAFE_F00D, a);
        dbg(0, 0, 16, 0, a);
        if (a !== 32'hCAFE_F00D) begin $display("FAIL: mscratch %08x", a); errs = errs + 1; end
        // x0 stays 0
        dbg(1, 0, 0, 32'hFFFF_FFFF, a);
        dbg(0, 0, 0, 0, a);
        if (a !== 0) begin $display("FAIL: x0 %08x", a); errs = errs + 1; end
        // single steps: addi x5,x5,1 ; j loop  (program at 0)
        stepi; stepi;
        dbg(0, 0, 5, 0, a);
        dbg(0, 1, 0, 0, p);
        if (a !== 32'd1001 || p !== 32'h0) begin
            $display("FAIL: after 2 steps x5=%0d pc=%08x", a, p); errs = errs + 1;
        end
        stepi;
        dbg(0, 1, 0, 0, p);
        if (p !== 32'h2) begin $display("FAIL: step pc %08x", p); errs = errs + 1; end
        // run freely, halt again, the count must have advanced
        dbg_halt = 0;
        repeat (3000) @(negedge clk);
        dbg_halt = 1;
        while (!dbg_halted) @(negedge clk);
        dbg(0, 0, 5, 0, b);
        if (b <= a) begin $display("FAIL: no progress %0d %0d", a, b); errs = errs + 1; end
        if (errs == 0) $display("PASS: debug port (W=%0d)", W);
        $finish;
    end
`else
    // ---------------- program run ----------------
    initial begin
        if (!$value$plusargs("HEX=%s", fname)) begin
            $display("FAIL: no +HEX"); $finish;
        end
        for (i = 0; i < WORDS; i = i + 1) mem[i] = 0;
        $readmemh(fname, mem);
        if ($value$plusargs("SEED=%d", seed)) ;
        if ($value$plusargs("WAIT=%d", maxwait)) ;
        if ($value$plusargs("MAXCYC=%d", maxcyc)) ;
        if ($value$plusargs("CEDIV=%d", cediv)) ;
        if ($value$plusargs("TRACE=%s", fname)) ftrace = $fopen(fname, "w");
        #20 rst_n = 1;
        wait (done);
        @(posedge clk);
        if (ftrace) $fclose(ftrace);
        if ($value$plusargs("SIG=%s", fname)) begin
            if (!$value$plusargs("SIG_BEGIN=%h", sig_b) || !$value$plusargs("SIG_END=%h", sig_e)) begin
                $display("FAIL: SIG_BEGIN/SIG_END"); $finish;
            end
            f = $fopen(fname, "w");
            for (v = sig_b; v < sig_e; v = v + 4) $fdisplay(f, "%08x", mem[v[31:2]]);
            $fclose(f);
        end
        if ($value$plusargs("REGS=%s", fname)) begin
            f = $fopen(fname, "w");
            for (d = 1; d < 16; d = d + 1) $fdisplay(f, "x%0d %08x", d, rf(d));
            $fclose(f);
        end
        $display("DONE: %0d cycles, %0d failed checks", cyc, asserts);
        $finish;
    end
`endif
endmodule

`default_nettype wire
