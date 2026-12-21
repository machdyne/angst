// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// tb_zufall_core: self-checking testbench for zufall_core.
//
// Uses the behavioural ring-oscillator model (rtl/prim/sim/zufall_ro.v) and a
// bit-banged I2C master (400 kHz). Run twice by sim/run.sh:
//   CHAR = 0  production configuration (ASIC and LP384 gateware)
//   CHAR = 1  LP384 characterization build (no I2C SDA hold)
//
// To keep simulation time short the eRO divider is reduced (DIV_BITS = 7,
// N = 128 at DIV = 0; LOW_BITS = 4, 16 periods in LOW mode)
// and the model jitter is exaggerated accordingly; the health-test cutoffs
// and windows are the real ones. Fault patterns for the health tests are
// forced onto the eRO output (simulation only; the device has no test-data
// path).

`timescale 1ns/1ps
`default_nettype none

`ifndef CHAR
`define CHAR 0
`endif

module tb_zufall_core;
    localparam CHAR = `CHAR;
    real TQ = 625.0;                          // I2C quarter period (400 kHz)
    localparam [6:0] ADDR = 7'h15;

    real TSYS = 20.0;                         // system clock period (50 MHz)
    reg  clk_run = 1'b1;
    reg  clk = 1'b0;
    always begin
        #(TSYS/2);
        if (clk_run) clk = ~clk;
    end

    reg arst_n = 1'b0;
    reg ro_en  = 1'b0;

    // I2C bus: open drain with pull-ups
    reg  scl = 1'b1;
    reg  tb_sda_low = 1'b0;
    wire sda_oe;
    wire sda = ~(tb_sda_low | sda_oe);

    wire ro1, ro2;
    wire out_bit, out_tgl, fault, p1, p2;

    // RO1 ~100 MHz, RO2 ~71 MHz (5 and 7 stages of 1 ns)
    zufall_ro #(.STAGES(5), .STAGE_PS(1000), .JITTER_PS(1500), .SEED(11)) u_ro1 (.en(ro_en), .osc(ro1));
    zufall_ro #(.STAGES(7), .STAGE_PS(1000), .JITTER_PS(1500), .SEED(23)) u_ro2 (.en(ro_en), .osc(ro2));

    zufall_core #(.DIV_BITS(7), .LOW_BITS(4), .I2C_HOLD(CHAR ? 0 : 1)) dut (
        .clk(clk), .arst_n(arst_n), .ro1(ro1), .ro2(ro2),
        .scl(scl), .sda_i(sda), .sda_oe(sda_oe),
        .out_bit(out_bit), .out_tgl(out_tgl), .fault(fault),
        .p1(p1), .p2(p2)
    );

    integer errors = 0;
    task fail(input [8*80-1:0] msg);
        begin
            $display("FAIL @%0t ns: %0s", $time, msg);
            errors = errors + 1;
        end
    endtask

    // ------------------------------------------------------------------
    // I2C master
    // ------------------------------------------------------------------
    task i2c_start;      // also repeated start
        begin
            tb_sda_low = 1'b0; #(TQ); scl = 1'b1; #(TQ);
            tb_sda_low = 1'b1; #(TQ); scl = 1'b0; #(TQ);
        end
    endtask

    task i2c_stop;
        begin
            tb_sda_low = 1'b1; #(TQ); scl = 1'b1; #(TQ);
            tb_sda_low = 1'b0; #(2*TQ);
        end
    endtask

    task i2c_wbyte(input [7:0] b, output ack);
        integer i;
        begin
            for (i = 7; i >= 0; i = i - 1) begin
                tb_sda_low = ~b[i]; #(TQ); scl = 1'b1; #(2*TQ); scl = 1'b0; #(TQ);
            end
            tb_sda_low = 1'b0; #(TQ); scl = 1'b1; #(TQ); ack = ~sda; #(TQ); scl = 1'b0; #(TQ);
        end
    endtask

    task i2c_rbyte(input send_ack, output [7:0] b);
        integer i;
        begin
            tb_sda_low = 1'b0;
            for (i = 7; i >= 0; i = i - 1) begin
                #(TQ); scl = 1'b1; #(TQ); b[i] = sda; #(TQ); scl = 1'b0; #(TQ);
            end
            tb_sda_low = send_ack; #(TQ); scl = 1'b1; #(2*TQ); scl = 1'b0; #(TQ);
            tb_sda_low = 1'b0;
        end
    endtask

    task reg_write(input [2:0] r, input [7:0] v);
        reg a0, a1, a2;
        begin
            i2c_start; i2c_wbyte({ADDR, 1'b0}, a0); i2c_wbyte({5'd0, r}, a1);
            i2c_wbyte(v, a2); i2c_stop;
            if (!(a0 && a1 && a2)) fail("I2C write not acknowledged");
        end
    endtask

    task reg_read(input [2:0] r, output [7:0] v);
        reg a0, a1, a2;
        begin
            i2c_start; i2c_wbyte({ADDR, 1'b0}, a0); i2c_wbyte({5'd0, r}, a1);
            i2c_start; i2c_wbyte({ADDR, 1'b1}, a2); i2c_rbyte(1'b0, v); i2c_stop;
            if (!(a0 && a1 && a2)) fail("I2C read not acknowledged");
        end
    endtask

    // burst read: auto-increment
    task reg_read2(input [2:0] r, output [7:0] v1, output [7:0] v2);
        reg a0, a1, a2;
        begin
            i2c_start; i2c_wbyte({ADDR, 1'b0}, a0); i2c_wbyte({5'd0, r}, a1);
            i2c_start; i2c_wbyte({ADDR, 1'b1}, a2);
            i2c_rbyte(1'b1, v1); i2c_rbyte(1'b0, v2); i2c_stop;
            if (!(a0 && a1 && a2)) fail("I2C burst read not acknowledged");
        end
    endtask

    // ------------------------------------------------------------------
    // Stream checker: every released bit must equal the raw bit that
    // produced it, in order.
    // ------------------------------------------------------------------
    reg  ref_q [0:65535];
    integer ref_wr = 0, ref_rd = 0;
    integer n_out = 0, n_ones = 0;

    always @(posedge clk)
        if (dut.u_engine.raw_valid && (dut.u_engine.out_ok || dut.u_engine.test_mode)) begin
            ref_q[ref_wr[15:0]] <= dut.u_engine.raw_bit;
            ref_wr <= ref_wr + 1;
        end

    // t_SU: OUT must change at least one clock edge before STROBE (counted
    // in clock edges, so that the check holds across clock-frequency changes)
    integer clk_edges = 0, edge_bit_change = -1;
    always @(posedge clk) clk_edges = clk_edges + 1;
    always @(out_bit) edge_bit_change = clk_edges;

    always @(out_tgl) if (arst_n) begin
        if (edge_bit_change >= 0 && clk_edges - edge_bit_change < 1)
            fail("OUT changed less than one clock before STROBE");
        if (ref_rd >= ref_wr) fail("strobe without accepted raw bit");
        else begin
            if (out_bit !== ref_q[ref_rd[15:0]]) fail("released bit differs from raw bit");
            ref_rd = ref_rd + 1;
        end
        n_out  = n_out + 1;
        n_ones = n_ones + out_bit;
    end else ;

    // FAULT must be high whenever bits must not be used (FAULT is registered:
    // it follows the condition one system clock later)
    // Host's view, independent of the RTL's release logic: on each STROBE
    // edge take OUT if FAULT is low. No accepted run of equal bits may reach
    // the repetition cutoff, i.e. the bit that fails the test never gets out.
    reg strobe_q = 1'b0, acc_last = 1'b0;
    integer acc_run = 0;
    always @(posedge clk) begin
        strobe_q <= dut.out_tgl;
        if (dut.out_tgl != strobe_q) begin
            if (!fault) begin
                acc_run = (dut.out_bit == acc_last) ? acc_run + 1 : 1;
                acc_last = dut.out_bit;
                if (acc_run >= dut.RCT_CUTOFF) fail("host accepted the bit that failed the RCT");
            end else acc_run = 0;
        end else if (fault) acc_run = 0;
    end

    reg bad_d = 1'b1;
    always @(posedge clk) begin
        if (!fault && bad_d) fail("FAULT low while alarmed / not ready / LOW mode");
        bad_d <= !dut.u_engine.out_ok || dut.u_engine.test_mode || dut.u_engine.clk_fault;
    end

    // ------------------------------------------------------------------
    // Forced eRO output (simulation-only fault injection)
    //   mode 0: off  1: constant 0  2: 0,0,1 repeating  3: 7/8 ones
    // ------------------------------------------------------------------
    integer force_mode = 0;
    integer fpos = 0;
    reg     fbit = 1'b0;
    always @(dut.u_engine.ero_tgl) begin
        case (force_mode)
            1: fbit = 1'b0;
            2: fbit = (fpos % 3 == 2);
            3: fbit = (fpos % 8 != 7);
            default: fbit = 1'b0;
        endcase
        fpos = fpos + 1;
    end
    task force_pattern(input integer mode);
        begin
            fpos = 0;
            force_mode = mode;
            if (mode == 0) release dut.u_engine.ero_bit;
            else           force dut.u_engine.ero_bit = fbit;
        end
    endtask

    reg saw_rct = 1'b0, saw_per = 1'b0, saw_apt = 1'b0;
    always @(posedge clk) begin
        if (dut.u_engine.fail_rct) saw_rct <= 1'b1;
        if (dut.u_engine.fail_per) saw_per <= 1'b1;
        if (dut.u_engine.fail_apt) saw_apt <= 1'b1;
    end
    task clear_saw;
        begin saw_rct = 1'b0; saw_per = 1'b0; saw_apt = 1'b0; end
    endtask

    // ------------------------------------------------------------------
    // helpers
    // ------------------------------------------------------------------
    reg [7:0] st, v, v2;

    localparam S_HEALTHY = 7, S_READY = 6, S_ALARM = 5, S_FREQ = 4, S_APT = 3,
               S_REP = 2;
    localparam [7:0] CFG_DEF = 8'h00;

    task wait_status(input integer bitpos, input real timeout_us, input [8*40-1:0] name);
        real t0;
        begin
            t0 = $realtime;
            st = 8'h00;
            while (!st[bitpos] && ($realtime - t0) < timeout_us * 1000.0) begin
                #(20_000);
                reg_read(3'd2, st);
            end
            if (!st[bitpos]) fail({"timeout waiting for ", name});
            else $display("  %0s after %0.0f us (STATUS=%02h)", name, ($realtime - t0) / 1000.0, st);
        end
    endtask

    task expect_no_strobes(input real us);
        integer n0;
        begin
            n0 = n_out;
            #(us * 1000.0);
            if (n_out != n0) fail("output strobes while FAULT");
        end
    endtask

    task do_clear;
        reg_write(3'd3, 8'h01);
    endtask

    task power_cycle;
        begin
            arst_n = 1'b0; ro_en = 1'b0;
            #(1000);
            arst_n = 1'b1; ro_en = 1'b1;
        end
    endtask

    integer n_before;

    initial begin
        $timeformat(-9, 0, " ns", 10);
        $display("=== zufall_core testbench, CHAR = %0d ===", CHAR);
        repeat (5) @(posedge clk);
        arst_n = 1'b1;
        ro_en  = 1'b1;

        // ---------------- 1. identification, startup, stream ----------------
        $display("[1] ID, startup, released stream");
        reg_read(3'd0, v); if (v !== 8'h41) fail("ID");
        reg_read(3'd1, v); if (v !== 8'h07) fail("VERSION");
        reg_read(3'd4, v); if (v !== CFG_DEF) fail("CONFIG reset value");
        reg_read2(3'd0, v, v2);
        if (v !== 8'h41 || v2 !== 8'h07) fail("burst read ID, VERSION");
        if (!fault) fail("FAULT low before startup");
        wait_status(S_HEALTHY, 6000.0, "HEALTHY");
        #(6_000_000);
        $display("  released %0d bits, %0d ones (%0.3f)", n_out, n_ones, n_ones * 1.0 / n_out);
        if (n_out < 2500) fail("too few output bits");
        if (n_ones * 1.0 / n_out < 0.45 || n_ones * 1.0 / n_out > 0.55) fail("output bias");
        reg_read(3'd2, st);
        if (st !== 8'hC1) fail("STATUS in normal operation should be C1");

        // ---------------- 2. register behaviour ----------------
        $display("[2] register behaviour");
        reg_write(3'd4, CFG_DEF);                        // defaults
        reg_write(3'd3, 8'h03);                          // not CLEAR: ignored
        reg_read(3'd2, st);
        if (st !== 8'hC1) fail("harmless writes changed STATUS");

        // ---------------- 3. RO1 stall, clear ----------------
        $display("[3] RO1 stalls, then CLEAR");
        u_ro1.stall = 1'b1;
        wait_status(S_FREQ, 2000.0, "C_FREQ");
        expect_no_strobes(300.0);
        u_ro1.stall = 1'b0;
        do_clear;
        reg_read(3'd2, st);
        if (st[S_ALARM] || st[S_READY]) fail("CLEAR did not reset alarm / ready");
        wait_status(S_HEALTHY, 6000.0, "HEALTHY again");

        // ---------------- 4. locked oscillators ----------------
        // RO1 period 10 ns, RO2 period 14 ns, N = 128: phase advances 0.2 RO1
        // periods per sample -> period-5 pattern, missed by the RCT and APT.
        $display("[4] oscillators lock (period-5 pattern)");
        clear_saw;
        u_ro1.lock_ps = 5000; u_ro1.lock = 1'b1;
        u_ro2.lock_ps = 7000; u_ro2.lock = 1'b1;
        wait_status(S_REP, 20000.0, "C_REP (periodicity)");
        if (!saw_per || saw_rct) fail("lock not caught by the periodicity test alone");
        if (saw_apt) fail("APT fired on locked pattern (test assumption broken)");
        expect_no_strobes(300.0);
        u_ro1.lock = 1'b0; u_ro2.lock = 1'b0;
        do_clear;
        wait_status(S_HEALTHY, 6000.0, "HEALTHY again");

        // ---------------- 5. health tests on forced patterns ----------------
        $display("[5] health tests on forced eRO patterns");
        clear_saw; force_pattern(1);
        wait_status(S_REP, 3000.0, "constant 0 -> C_REP");
        if (!saw_rct) fail("constant: RCT did not fire");
        force_pattern(0); do_clear;
        wait_status(S_HEALTHY, 6000.0, "HEALTHY again");

        clear_saw; force_pattern(2);
        wait_status(S_REP, 6000.0, "0,0,1 -> C_REP");
        if (!saw_per || saw_rct || saw_apt) fail("0,0,1: periodicity test alone should fire");
        force_pattern(0); do_clear;
        wait_status(S_HEALTHY, 6000.0, "HEALTHY again");

        clear_saw; force_pattern(3);
        wait_status(S_APT, 6000.0, "7/8 ones -> C_APT");
        if (!saw_apt) fail("biased: APT did not fire");
        force_pattern(0); do_clear;
        wait_status(S_HEALTHY, 6000.0, "HEALTHY again");

        // ---------------- 6. DIV, FWIN, LOW ----------------
        $display("[6] DIV = 1 halves the bit rate");
        begin : divtest
            integer n0, n1, n2;
            n0 = n_out; #(1_000_000); n1 = n_out - n0;
            reg_write(3'd4, 8'h04);                      // DIV = 1, N = 256
            reg_read(3'd4, v); if (v !== 8'h04) fail("CONFIG readback DIV");
            do_clear;
            wait_status(S_HEALTHY, 8000.0, "HEALTHY with DIV = 1");
            n0 = n_out; #(1_000_000); n2 = n_out - n0;
            $display("  bits per ms: DIV 0 %0d, DIV 1 %0d", n1, n2);
            if (n2 * 2 > n1 + n1 / 8 || n2 * 2 < n1 - n1 / 8) fail("DIV = 1 did not halve the rate");
            reg_write(3'd4, 8'h00); do_clear;
            wait_status(S_HEALTHY, 6000.0, "HEALTHY with DIV = 0");
        end
        $display("[6a] FWIN at 50 MHz: 1 (2048 clocks) still in bounds, 2 (512) -> C_FREQ");
        reg_write(3'd4, 8'h10); do_clear;                // FWIN = 1
        wait_status(S_HEALTHY, 6000.0, "HEALTHY with FWIN = 1");
        reg_write(3'd4, 8'h20); do_clear;                // FWIN = 2
        wait_status(S_FREQ, 3000.0, "C_FREQ with FWIN = 2");
        reg_write(3'd4, 8'h00); do_clear;
        wait_status(S_HEALTHY, 6000.0, "HEALTHY with FWIN = 0");
        $display("[6c] LOW: FAULT high, raw samples at 2^LOW_BITS, also during alarms");
        begin : lowtest
            integer n0, n1;
            n0 = n_out; #(1_000_000); n0 = n_out - n0;           // DIV 0 rate
            reg_write(3'd4, 8'h01);
            reg_read(3'd4, v);
            if (v !== 8'h01) fail("CONFIG.LOW readback");
            #(1_000);
            reg_read(3'd2, st);
            if (st[S_HEALTHY] || !fault) fail("LOW did not raise FAULT");
            n1 = n_out; #(1_000_000); n1 = n_out - n1;
            $display("  bits per ms: normal %0d, LOW %0d", n0, n1);
            if (n1 < 6 * n0) fail("LOW did not raise the sample rate ~8x");
            // a stuck source must alarm but samples keep flowing in LOW mode
            force_pattern(1);
            #(200_000);
            reg_read(3'd2, st);
            if (!st[S_REP]) fail("LOW: repetition test did not fire on a stuck source");
            n1 = n_out; #(200_000);
            if (n_out - n1 < 100) fail("LOW: samples stopped during an alarm");
            if (!fault) fail("LOW: FAULT low during an alarm");
            force_pattern(0);
            reg_write(3'd4, 8'h00); do_clear;
            wait_status(S_HEALTHY, 6000.0, "HEALTHY after leaving LOW");
        end
        $display("[6b] I2C bus recovery: master aborts a read with SDA held low");
        // case 0: abort inside ID (0x41) after 3 bits; case 1: abort at the
        // first bit of a reserved register (0x00), the worst case (9 clocks)
        begin : recov
            reg a0, a1, a2;
            integer c, k, stuck;
            for (c = 0; c < 2; c = c + 1) begin
                i2c_start; i2c_wbyte({ADDR, 1'b0}, a0);
                i2c_wbyte(c ? 8'd5 : 8'd0, a1);
                i2c_start; i2c_wbyte({ADDR, 1'b1}, a2);
                for (k = 0; k < (c ? 0 : 3); k = k + 1) begin
                    #(TQ); scl = 1'b1; #(2*TQ); scl = 1'b0; #(TQ);
                end
                #(TQ);
                if (sda) fail("recovery test: expected slave to hold SDA low");
                stuck = 0;
                for (k = 0; k < 9 && !sda; k = k + 1) begin
                    scl = 1'b1; #(2*TQ); scl = 1'b0; #(2*TQ);
                    stuck = k + 1;
                end
                if (!sda) fail("SDA still low after 9 recovery clocks");
                else $display("  case %0d: SDA released after %0d clocks", c, stuck);
                i2c_stop;
                reg_read(3'd1, v);
                if (v !== 8'h07) fail("I2C not usable after recovery");
            end
        end

        // ---------------- 7. system clock stops ----------------
        $display("[7] system clock stops for 60 us");
        clk_run = 1'b0;
        #(35_000);                                       // <= 2 timebase ticks (2 x 1024 RO2 periods)
        if (!fault) fail("FAULT not forced while the system clock is stopped");
        else $display("  FAULT high while the clock is stopped");
        #(25_000);
        clk_run = 1'b1;
        #(2_000);
        reg_read(3'd2, st);
        if (!st[S_FREQ] || !fault) fail("clock loss not latched as C_FREQ after restart");
        else $display("  after restart: STATUS=%02h (C_FREQ latched)", st);
        do_clear;
        wait_status(S_HEALTHY, 6000.0, "HEALTHY after CLEAR");

        // ---------------- 8. 25 MHz system clock ----------------
        $display("[8] 25 MHz system clock with FWIN = 1");
        reg_write(3'd4, 8'h10);                          // FWIN = 1
        TSYS = 40.0;
        do_clear;
        wait_status(S_HEALTHY, 8000.0, "HEALTHY at 25 MHz");
        n_before = n_out;
        #(2_000_000);
        if (n_out - n_before < 500) fail("too few bits at 25 MHz");
        $display("[8b] FWIN = 0 at 25 MHz must alarm");
        reg_write(3'd4, 8'h00);
        do_clear;
        wait_status(S_FREQ, 2000.0, "C_FREQ");
        TSYS = 20.0;
        do_clear;
        wait_status(S_HEALTHY, 6000.0, "HEALTHY back at 50 MHz");

        // ---------------- 8c. clock sweep ----------------
        // Each case: write FWIN at 50 MHz, switch the clock (and the I2C
        // speed to the datasheet rule), CLEAR, check startup, bits, STATUS.
        begin : sweep
            integer c, n0;
            real    f_mhz [0:5];
            reg [1:0] fw [0:5];
            real    tq [0:5];
            f_mhz[0] = 48.0;  fw[0] = 2'd0; tq[0] = 625.0;    // 400 kHz
            f_mhz[1] = 24.0;  fw[1] = 2'd1; tq[1] = 625.0;    // 400 kHz
            f_mhz[2] = 12.0;  fw[2] = 2'd1; tq[2] = 2500.0;   // 100 kHz
            f_mhz[3] = 8.0;   fw[3] = 2'd2; tq[3] = 2500.0;   // 100 kHz
            f_mhz[4] = 1.0;   fw[4] = 2'd3; tq[4] = 12500.0;  // 20 kHz (START hold >= 12 clocks)
            f_mhz[5] = 72.0;  fw[5] = 2'd0; tq[5] = 625.0;    // 400 kHz
            for (c = 0; c < 6; c = c + 1) begin
                $display("[8c] %0.1f MHz system clock, FWIN = %0d, SCL %0.1f kHz",
                         f_mhz[c], fw[c], 1.0e6 / (4.0 * tq[c]));
                reg_write(3'd4, {2'b00, fw[c], 4'h0});
                TSYS = 1000.0 / f_mhz[c];
                TQ   = tq[c];
                #(20_000);
                do_clear;
                wait_status(S_HEALTHY, 12000.0, "HEALTHY");
                n0 = n_out;
                #(1_000_000);
                if (n_out - n0 < 250) fail("too few bits in clock sweep");
                reg_read(3'd2, st);
                if (st !== 8'hC1) fail("STATUS in clock sweep");
                reg_read(3'd4, v);
                if (v !== {2'b00, fw[c], 4'h0}) fail("CONFIG readback in clock sweep");
                TSYS = 20.0;
                TQ   = 625.0;
                reg_write(3'd4, 8'h00);
                do_clear;
                wait_status(S_HEALTHY, 8000.0, "HEALTHY back at 50 MHz");
            end
        end

        // ---------------- 9. RO2 stall ----------------
        $display("[9] RO2 stalls");
        u_ro2.stall = 1'b1;
        wait_status(S_FREQ, 2000.0, "C_FREQ");
        expect_no_strobes(300.0);

        $display("");
        if (errors == 0) $display("PASS: all scenarios (CHAR = %0d)", CHAR);
        else             $display("FAIL: %0d error(s) (CHAR = %0d)", errors, CHAR);
        $finish;
    end

    initial begin
        #(400_000_000);
        $display("FAIL: global timeout");
        $finish;
    end
endmodule

`default_nettype wire
