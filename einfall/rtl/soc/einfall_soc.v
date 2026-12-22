// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// einfall_soc: Angst Einfall, technology independent.
//
// Nudel CPU, 2 KB SRAM, SPI memory (execute in place, writes, raw), boot
// check and boot window, the minimal Sechs module with the loader, SYS and
// TIMER with sleep. C/D peripherals, CRC, watchdog and Zufall follow.
//
// Address map: SRAM 0x0000_0000 (2 KB), SPI memory 0x2000_0000 (16 MB),
// peripherals 0x4000_0000 + 0x100 * n. Anything else is a bus error.

`timescale 1ns/1ps
`default_nettype none

module einfall_soc #(
    parameter       W             = 1,
    parameter [7:0] REV           = 8'h00,
    parameter       BOOTWIN_LOG2  = 24,     // boot window 2^n clocks
    parameter       XTIMEOUT_LOG2 = 18,
    parameter       ZUFALL        = 1,      // 0: build without Zufall
    parameter       ZDIV_BITS     = 12,     // Zufall eRO sampling (simulation: 7)
    parameter       ZLOW_BITS     = 6
) (
    input  wire        clk,
    input  wire        rst_n,           // RESETN pad (asynchronous)

    // Sechs A/B (open drain: *_oe = 1 pulls low)
    input  wire        scl_i,
    input  wire        sda_i,
    output wire        scl_oe,
    output wire        sda_oe,

    // SPI memory
    output wire        mcs_n,
    output wire        msck,
    output wire        mosi,
    input  wire        miso,

    // C/D: index 0 = C, 1 = D
    output wire [1:0]  cd_oe,
    output wire [1:0]  cd_o,
    output wire [1:0]  cd_pu,           // pull-up enable
    output wire [1:0]  cd_pd,           // pull-down enable
    input  wire [1:0]  cd_i,

    // Zufall ring oscillators (technology cells outside the SoC)
    input  wire        zro1,
    input  wire        zro2
);
    // ================================================================
    // reset
    // ================================================================
    reg  [1:0] prst;
    always @(posedge clk or negedge rst_n)
        if (!rst_n) prst <= 2'b00; else prst <= {prst[0], 1'b1};
    wire pad_rst_n = prst[1];

    wire       swreset, sechs_reset, run_pulse, wdt_bite;
    reg  [3:0] srst;                    // soft reset stretch
    reg  [3:0] crst;                    // CPU restart (RUN)
    reg  [5:0] rstcause;
    wire [5:0] rstcause_clr;
    always @(posedge clk or negedge pad_rst_n)
        if (!pad_rst_n) begin
            srst <= 4'd0; crst <= 4'd0; rstcause <= 6'b000001;
        end else begin
            srst <= (swreset || sechs_reset || wdt_bite) ? 4'hF : {srst[2:0], 1'b0};
            crst <= run_pulse ? 4'hF : {crst[2:0], 1'b0};
            rstcause <= (rstcause & ~rstcause_clr) |
                        {run_pulse, swreset, sechs_reset, wdt_bite, 2'b00};
        end
    wire sys_rst_n = pad_rst_n & !srst[3];
    wire cpu_rst_n = sys_rst_n & !crst[3];

    // ================================================================
    // CPU
    // ================================================================
    wire        ibus_req, ibus_cont, dbus_req, dbus_we;
    wire [31:0] ibus_adr, dbus_adr, dbus_wdata;
    wire [3:0]  dbus_be;
    reg         ibus_ack, ibus_err, dbus_ack, dbus_err;
    reg  [15:0] ibus_rdata;
    reg  [31:0] dbus_rdata;
    wire        irq_ext, irq_timer, irq_soft, cpu_sleep, dbg_halted, retire;
    reg         dbg_halt;
    wire        dbg_req, dbg_we, dbg_pc, dbg_step, dbg_ack;
    wire [4:0]  dbg_slot;
    wire [31:0] dbg_wdata, dbg_rdata;
    wire        ce;

    nudel_core #(.W(W)) u_cpu (
        .clk(clk), .rst_n(cpu_rst_n), .ce(ce),
        .ibus_req(ibus_req), .ibus_adr(ibus_adr), .ibus_cont(ibus_cont),
        .ibus_ack(ibus_ack), .ibus_err(ibus_err), .ibus_rdata(ibus_rdata),
        .dbus_req(dbus_req), .dbus_we(dbus_we), .dbus_adr(dbus_adr), .dbus_be(dbus_be),
        .dbus_wdata(dbus_wdata), .dbus_ack(dbus_ack), .dbus_err(dbus_err),
        .dbus_rdata(dbus_rdata),
        .irq_ext(irq_ext), .irq_timer(irq_timer), .irq_soft(irq_soft), .sleep(cpu_sleep),
        .dbg_halt(dbg_halt), .dbg_halted(dbg_halted), .dbg_step(dbg_step),
        .dbg_req(dbg_req), .dbg_we(dbg_we), .dbg_pc(dbg_pc), .dbg_slot(dbg_slot),
        .dbg_wdata(dbg_wdata), .dbg_rdata(dbg_rdata), .dbg_ack(dbg_ack), .retire(retire)
    );

    // ================================================================
    // boot window and CPU control
    // ================================================================
    wire        boot_busy, mem_found, addr_ok, trim_ok, img_valid, img_bad;
    wire [6:0]  cfg_addr;
    wire [5:0]  cfg_trim;
    wire [31:0] entry;
    wire [23:0] protect_img;
    wire [1:0]  awidth;
    wire        halt, prog, check_req, addressed, sleeping;
    reg         boot_start, cfg_load;
    reg         cfg_done;
    wire        boot_done_pulse;
    wire        sx_irq;
    wire        cs_pc;
    reg  [BOOTWIN_LOG2:0] win;
    wire        win_open = !win[BOOTWIN_LOG2];
    reg         booted;                 // first check done
    reg         released;               // CPU allowed to run
    reg         prog_d, started_sram;
    reg  [1:0]  cs;                     // start sequence
    reg         c_req;
    localparam [1:0] C_WAIT = 2'd0, C_PC = 2'd1, C_RUN = 2'd2;

    always @(posedge clk or negedge sys_rst_n)
        if (!sys_rst_n) begin
            win <= 0; boot_start <= 1'b0; cfg_load <= 1'b0; booted <= 1'b0;
            prog_d <= 1'b0; started_sram <= 1'b0;
        end else begin
            boot_start <= 1'b0;
            cfg_load <= 1'b0;
            if (!booted && !boot_busy && !boot_start && win == 0) boot_start <= 1'b1;
            if (boot_start) booted <= 1'b1;
            if (booted && !boot_busy && !boot_start && !cfg_done) cfg_load <= 1'b1;
            if (addressed && win_open) win <= 0;
            else if (win_open) win <= win + 1'b1;
            prog_d <= prog;
            if (run_pulse) started_sram <= 1'b0;
            else if (prog_d && !prog && !released) started_sram <= 1'b1;   // GO
        end

    always @(posedge clk or negedge sys_rst_n)
        if (!sys_rst_n) cfg_done <= 1'b0;
        else if (cfg_load) cfg_done <= 1'b1;

    // start sequence: CPU held until the window has ended, then PC = entry
    always @(posedge clk or negedge cpu_rst_n)
        if (!cpu_rst_n) begin
            cs <= C_WAIT; released <= 1'b0; c_req <= 1'b0;
        end else begin
            c_req <= 1'b0;
            case (cs)
            C_WAIT:
                if (started_sram && !prog && !halt)
                    begin released <= 1'b1; cs <= C_RUN; end
                else if (!win_open && cfg_done && !boot_busy && img_valid &&
                         !halt && !prog && dbg_halted) begin
                    c_req <= 1'b1;
                    cs <= C_PC;
                end
            C_PC:
                if (s_dbg_ack) begin released <= 1'b1; cs <= C_RUN; end
            default: ;                          // C_RUN
            endcase
        end

    always @(*) dbg_halt = !released || halt || prog;

    // debug port: start sequence, or the loader in programming mode
    wire        l_dbg_req, l_dbg_we, l_dbg_pc, l_dbg_step;
    wire [4:0]  l_dbg_slot;
    wire [31:0] l_dbg_wdata;
    wire        s_dbg_ack = dbg_ack;
    assign dbg_req   = c_req | l_dbg_req;
    assign dbg_we    = c_req ? 1'b1 : l_dbg_we;
    assign dbg_pc    = c_req ? 1'b1 : l_dbg_pc;
    assign dbg_slot  = l_dbg_slot;
    assign dbg_wdata = c_req ? entry : l_dbg_wdata;
    assign dbg_step  = l_dbg_step;

    // CPU clock enable: undivided while held, stopped while asleep
    wire [2:0] cpudiv;
    reg  [6:0] dcnt;
    always @(posedge clk or negedge sys_rst_n)
        if (!sys_rst_n) dcnt <= 7'd0;
        else dcnt <= dcnt + 1'b1;
    wire div_en = (cpudiv == 3'd0) || ((dcnt & ((7'd1 << cpudiv) - 7'd1)) == 7'd0);
    assign ce = dbg_halt ? 1'b1 : (div_en && !sleeping);

    // ================================================================
    // bus
    // ================================================================
    // masters: 0 loader, 1 CPU data, 2 CPU instruction
    wire        lb_req, lb_we;
    wire [31:0] lb_adr, lb_wdata;
    wire [3:0]  lb_be;
    reg         lb_ack, lb_err;
    reg  [31:0] lb_rdata;

    reg         ip, dp;                 // CPU request in flight / answered
    reg         ir, dr;                 // response held for the CPU
    reg  [31:0] last_ia;
    wire [31:0] ia = ibus_cont ? last_ia + 32'd2 : ibus_adr;

    reg         b_busy;
    reg  [1:0]  b_m;
    reg         b_we;
    reg  [31:0] b_adr, b_wdata;
    reg  [3:0]  b_be;
    reg         b_ack, b_err;
    reg  [31:0] b_rdata;
    reg         t_go;
    reg         s_done, s_pend;

    wire i_want = ibus_req && !ip && !ir;
    wire d_want = dbus_req && !dp && !dr;

    // slaves
    wire t_sram = b_adr[31:11] == 21'd0;
    wire t_xip  = b_adr[31:24] == 8'h20;
    wire t_per  = b_adr[31:12] == 20'h40000 && b_adr[11:8] <= 4'hA;
    wire t_sys  = t_per && b_adr[11:8] == 4'h0;
    wire t_sx   = t_per && b_adr[11:8] == 4'h1;
    wire t_tim  = t_per && b_adr[11:8] == 4'h2;
    wire t_spi  = t_per && b_adr[11:8] == 4'h4;
    wire t_wdt  = t_per && b_adr[11:8] == 4'h3;
    wire t_crc  = t_per && b_adr[11:8] == 4'h5;
    wire t_gpio = t_per && b_adr[11:8] == 4'h6;
    wire t_uart = t_per && b_adr[11:8] == 4'h7;
    wire t_pwm  = t_per && b_adr[11:8] == 4'h8;
    wire t_i2cm = t_per && b_adr[11:8] == 4'h9;
    wire t_zuf  = t_per && b_adr[11:8] == 4'hA && ZUFALL != 0;

    // SRAM
    reg         s_go;
    wire        win_req, win_we;
    wire [6:0]  win_adr;
    wire [7:0]  win_wdata;
    reg         win_ack;
    wire [7:0]  win_rdata;
    wire [31:0] s_q;

    // SPI
    wire        spi_rd_ack, spi_wr_ack, raw_ack;
    wire [31:0] spi_rd_data;
    wire [7:0]  raw_rx;
    wire        boot_rd_req, boot_inval;
    wire [23:0] boot_rd_adr;
    reg         x_rd_req, x_wr_req;
    wire        l_raw_sel, l_raw_req, unlock_pulse;
    wire [7:0]  l_raw_tx;
    reg         unlocked;
    reg  [23:0] protect;
    reg         f_raw_mode, f_raw_sel, f_raw_req;
    reg  [7:0]  f_raw_tx;
    wire [31:0] rdcnt;
    reg         rdcnt_we;
    wire [31:0] rdcnt_wd = b_wdata;

    // peripherals
    reg         sys_req, sx_req, spi_preq;
    wire        sys_ack, sx_ack;
    wire [31:0] sys_rdata, sx_rdata;
    reg         spi_pack;
    reg         pq_req;                 // WDT, CRC, GPIO, UART, PWM, I2CM, ZUFALL
    wire        pq_ack;
    wire [31:0] pq_rdata;
    reg  [31:0] spi_prdata;

    wire        boot_owns;
    wire        x_rd_ok = x_rd_req && spi_rd_ack && !boot_owns;
    // the configuration block (0x10-0x1F) stays writable for the firmware
    wire        b_store_prot = b_we && t_xip && !prog && !unlocked && b_adr[23:0] < protect &&
                               b_adr[23:4] != 20'd1;

    always @(posedge clk or negedge cpu_rst_n)
        if (!cpu_rst_n) begin
            ip <= 1'b0; dp <= 1'b0; ir <= 1'b0; dr <= 1'b0; last_ia <= 32'd0;
            ibus_ack <= 1'b0; ibus_err <= 1'b0; ibus_rdata <= 16'd0;
            dbus_ack <= 1'b0; dbus_err <= 1'b0; dbus_rdata <= 32'd0;
            lb_ack <= 1'b0; lb_err <= 1'b0; lb_rdata <= 32'd0;
            b_busy <= 1'b0; b_m <= 2'd0; b_we <= 1'b0; b_adr <= 32'd0; b_wdata <= 32'd0;
            b_be <= 4'd0; b_ack <= 1'b0; b_err <= 1'b0; b_rdata <= 32'd0;
            s_go <= 1'b0; x_rd_req <= 1'b0; x_wr_req <= 1'b0; t_go <= 1'b0;
            sys_req <= 1'b0; sx_req <= 1'b0; spi_preq <= 1'b0; pq_req <= 1'b0;
        end else begin
            lb_ack <= 1'b0; lb_err <= 1'b0;
            // CPU responses are held until the core samples them (ce)
            if (ce) begin
                if (ir) begin ir <= 1'b0; ibus_ack <= 1'b0; ibus_err <= 1'b0; end
                if (dr) begin dr <= 1'b0; dbus_ack <= 1'b0; dbus_err <= 1'b0; end
            end
            b_ack <= 1'b0; b_err <= 1'b0;
            s_go <= 1'b0;

            if (!b_busy) begin
                if (lb_req && !lb_ack && !lb_err) begin
                    b_busy <= 1'b1; b_m <= 2'd0; b_we <= lb_we; b_adr <= lb_adr;
                    b_be <= lb_be; b_wdata <= lb_wdata;
                end else if (d_want) begin
                    b_busy <= 1'b1; b_m <= 2'd1; b_we <= dbus_we; b_adr <= dbus_adr;
                    b_be <= dbus_be; b_wdata <= dbus_wdata; dp <= 1'b1;
                end else if (i_want) begin
                    b_busy <= 1'b1; b_m <= 2'd2; b_we <= 1'b0;
                    b_adr <= {ia[31:2], 2'b00}; b_be <= 4'hF; last_ia <= ia; ip <= 1'b1;
                end
            end else if (!b_ack && !b_err && !t_go) begin
                // start the slave access
                t_go <= 1'b1;
                if (t_sram) s_go <= 1'b1;
                else if (t_xip) begin
                    if (b_store_prot) b_err <= 1'b1;
                    else if (b_we) x_wr_req <= 1'b1;
                    else x_rd_req <= 1'b1;
                end else if (t_per && b_be == 4'hF) begin
                    if (t_sys || t_tim) sys_req <= 1'b1;
                    else if (t_sx) sx_req <= 1'b1;
                    else if (t_spi) spi_preq <= 1'b1;
                    else if (t_wdt | t_crc | t_gpio | t_uart | t_pwm | t_i2cm | t_zuf) pq_req <= 1'b1;
                    else b_err <= 1'b1;
                end else b_err <= 1'b1;
            end

            // slave completions: every slave's read data is 0 unless it
            // answers, so the read data is the OR of all of them
            if (s_done) b_ack <= 1'b1;
            if (x_rd_ok) begin x_rd_req <= 1'b0; b_ack <= 1'b1; end
            if (x_wr_req && spi_wr_ack) begin x_wr_req <= 1'b0; b_ack <= 1'b1; end
            if (sys_req && sys_ack) begin sys_req <= 1'b0; b_ack <= 1'b1; end
            if (sx_req && sx_ack) begin sx_req <= 1'b0; b_ack <= 1'b1; end
            if (spi_preq && spi_pack) begin spi_preq <= 1'b0; b_ack <= 1'b1; end
            if (pq_req && pq_ack) begin pq_req <= 1'b0; b_ack <= 1'b1; end
            if (s_done | x_rd_ok | (sys_req & sys_ack) | (sx_req & sx_ack) | (spi_preq & spi_pack) |
                (pq_req & pq_ack))
                b_rdata <= (s_done ? s_q : 32'd0) | (x_rd_ok ? spi_rd_data : 32'd0) |
                           sys_rdata | sx_rdata | (spi_pack ? spi_prdata : 32'd0) | pq_rdata;

            // deliver
            if (b_ack || b_err) begin
                b_busy <= 1'b0;
                t_go <= 1'b0;
                case (b_m)
                2'd0: begin lb_ack <= b_ack; lb_err <= b_err; lb_rdata <= b_rdata; end
                2'd1: begin
                    dbus_ack <= b_ack; dbus_err <= b_err; dbus_rdata <= b_rdata;
                    dp <= 1'b0; dr <= 1'b1;
                end
                default: begin
                    ibus_ack <= b_ack; ibus_err <= b_err;
                    ibus_rdata <= last_ia[1] ? b_rdata[31:16] : b_rdata[15:0];
                    ip <= 1'b0; ir <= 1'b1;
                end
                endcase
            end
        end

    // SRAM: one port; the program-register window has priority
    wire        win_sel = win_req && !win_ack;
    wire        bus_sel = !win_sel && (s_go || s_pend) && !s_done;
    reg  [1:0]  win_lane;
    wire [31:0] ram_q;
    einfall_sram u_sram (
        .clk(clk), .en(win_sel | bus_sel),
        .adr(win_sel ? {4'hF, win_adr[6:2]} : b_adr[10:2]),
        .we(win_sel ? (win_we ? 4'b0001 << win_adr[1:0] : 4'b0000) : (b_we ? b_be : 4'b0000)),
        .wdata(win_sel ? {4{win_wdata}} : b_wdata),
        .rdata(ram_q)
    );
    assign s_q       = ram_q;
    assign win_rdata = ram_q[win_lane*8 +: 8];

    always @(posedge clk or negedge sys_rst_n)
        if (!sys_rst_n) begin
            s_done <= 1'b0; s_pend <= 1'b0; win_ack <= 1'b0; win_lane <= 2'd0;
        end else begin
            s_done <= 1'b0;
            win_ack <= 1'b0;
            if (s_go) s_pend <= 1'b1;
            if (win_sel) begin
                win_lane <= win_adr[1:0];
                win_ack <= 1'b1;
            end else if (bus_sel) begin
                s_done <= 1'b1;
                s_pend <= 1'b0;
            end
        end

    // ================================================================
    // SPI memory
    // ================================================================
    assign boot_owns = boot_busy | boot_start | check_req;
    wire spi_rd_req = boot_owns ? boot_rd_req : x_rd_req;
    wire [23:0] spi_rd_adr = boot_owns ? boot_rd_adr : {b_adr[23:2], 2'b00};

    wire crc_init, crc_valid, crc_busy;
    wire [7:0]  crc_byte;
    wire [31:0] crc_value;

    einfall_spi u_spi (
        .clk(clk), .rst_n(sys_rst_n),
        .mcs_n(mcs_n), .msck(msck), .mosi(mosi), .miso(miso),
        .awidth(awidth),
        .rd_req(spi_rd_req), .rd_adr(spi_rd_adr), .rd_ack(spi_rd_ack), .rd_data(spi_rd_data),
        .wr_req(x_wr_req), .wr_adr({b_adr[23:2], 2'b00}), .wr_be(b_be), .wr_data(b_wdata),
        .wr_ack(spi_wr_ack),
        .raw_mode(l_raw_sel | f_raw_mode), .raw_sel(l_raw_sel | f_raw_sel),
        .raw_req(l_raw_req | f_raw_req), .raw_tx(l_raw_req ? l_raw_tx : f_raw_tx),
        .raw_ack(raw_ack), .raw_rx(raw_rx),
        .close_req(sleeping | cpu_sleep), .inval(boot_inval | l_raw_sel | f_raw_mode | crst[3]),
        .rdcnt(rdcnt), .rdcnt_we(rdcnt_we), .rdcnt_wd(rdcnt_wd)
    );

    // one CRC engine: the boot check while it runs, else the CRC peripheral
    wire        pc_init, pc_mode, pc_valid;
    wire [7:0]  pc_byte;
    einfall_crc u_bcrc (
        .clk(clk), .rst_n(sys_rst_n),
        .init(boot_owns ? crc_init : pc_init), .mode_in(boot_owns ? 1'b0 : pc_mode),
        .in_valid(boot_owns ? crc_valid : pc_valid), .in_byte(boot_owns ? crc_byte : pc_byte),
        .busy(crc_busy), .value(crc_value)
    );

    einfall_boot u_boot (
        .clk(clk), .rst_n(sys_rst_n), .start(boot_start | check_req),
        .awidth(awidth), .inval(boot_inval),
        .rd_req(boot_rd_req), .rd_adr(boot_rd_adr), .rd_ack(spi_rd_ack & boot_owns),
        .rd_data(spi_rd_data),
        .crc_init(crc_init), .crc_valid(crc_valid), .crc_byte(crc_byte),
        .crc_busy(crc_busy), .crc_value(crc_value),
        .busy(boot_busy), .mem_found(mem_found), .addr_ok(addr_ok), .cfg_addr(cfg_addr),
        .trim_ok(trim_ok), .cfg_trim(cfg_trim), .img_valid(img_valid), .img_bad(img_bad),
        .entry(entry), .protect(protect_img)
    );

    // SPI registers (SPI block): STAT, PROTECT, RAWCTL, RAWDATA, RDCNT
    reg werr;
    always @(posedge clk or negedge sys_rst_n)
        if (!sys_rst_n) begin
            unlocked <= 1'b0; protect <= 24'd0; f_raw_mode <= 1'b0; f_raw_sel <= 1'b0;
            f_raw_req <= 1'b0; f_raw_tx <= 8'd0; rdcnt_we <= 1'b0;
            spi_pack <= 1'b0; spi_prdata <= 32'd0; werr <= 1'b0;
        end else begin
            spi_pack <= 1'b0;
            rdcnt_we <= 1'b0;
            if (unlock_pulse) begin unlocked <= 1'b1; protect <= 24'd0; end
            if (cfg_load || (check_req == 1'b0 && boot_done_pulse))
                if (!unlocked) protect <= protect_img;
            if (b_store_prot && b_busy && !t_go) werr <= 1'b1;
            if (f_raw_req && raw_ack) begin f_raw_req <= 1'b0; spi_prdata <= {24'd0, raw_rx}; spi_pack <= 1'b1; end
            if (!unlocked) begin f_raw_mode <= 1'b0; f_raw_sel <= 1'b0; end
            if (spi_preq && !spi_pack && !f_raw_req) begin
                case (b_adr[7:2])
                6'h00: begin
                    spi_prdata <= {26'd0, awidth, 1'b0, unlocked, werr, x_wr_req};
                    if (b_we && b_wdata[1]) werr <= 1'b0;
                    spi_pack <= 1'b1;
                end
                6'h01: begin
                    spi_prdata <= {8'd0, protect};
                    if (b_we && b_wdata[23:0] > protect) protect <= b_wdata[23:0];
                    spi_pack <= 1'b1;
                end
                6'h02: begin
                    spi_prdata <= {30'd0, f_raw_mode, f_raw_sel};
                    if (b_we && unlocked) begin f_raw_sel <= b_wdata[0]; f_raw_mode <= b_wdata[1]; end
                    spi_pack <= 1'b1;
                end
                6'h03: begin
                    if (b_we && f_raw_mode && !l_raw_sel) begin
                        f_raw_req <= 1'b1; f_raw_tx <= b_wdata[7:0];
                    end else begin
                        spi_prdata <= {24'd0, raw_rx};
                        spi_pack <= 1'b1;
                    end
                end
                6'h04: begin
                    spi_prdata <= rdcnt;
                    if (b_we) rdcnt_we <= 1'b1;
                    spi_pack <= 1'b1;
                end
                default: begin spi_prdata <= 32'd0; spi_pack <= 1'b1; end
                endcase
            end
        end

    reg boot_busy_d;
    always @(posedge clk or negedge sys_rst_n)
        if (!sys_rst_n) boot_busy_d <= 1'b0; else boot_busy_d <= boot_busy;
    assign boot_done_pulse = boot_busy_d && !boot_busy;

    // ================================================================
    // Sechs slave and loader
    // ================================================================
    einfall_sechs #(.XTIMEOUT_LOG2(XTIMEOUT_LOG2)) u_sechs (
        .clk(clk), .rst_n(sys_rst_n), .restart(crst[3]),
        .scl_i(scl_i), .sda_i(sda_i), .scl_oe(scl_oe), .sda_oe(sda_oe),
        .cfg_load(cfg_load), .cfg_addr_ok(addr_ok), .cfg_addr(cfg_addr),
        .boot_window(win_open), .hw_fault(img_bad && cfg_done), .img_valid(img_valid),
        .mem_found(mem_found), .awidth(awidth), .boot_busy(boot_busy), .addressed(addressed),
        .cpu_running(released && !halt && !prog), .cpu_halted(dbg_halted),
        .halt(halt), .prog(prog), .run_pulse(run_pulse), .reset_pulse(sechs_reset),
        .check_req(check_req),
        .win_req(win_req), .win_we(win_we), .win_adr(win_adr), .win_wdata(win_wdata),
        .win_ack(win_ack), .win_rdata(win_rdata),
        .lb_req(lb_req), .lb_we(lb_we), .lb_adr(lb_adr), .lb_be(lb_be), .lb_wdata(lb_wdata),
        .lb_ack(lb_ack), .lb_err(lb_err), .lb_rdata(lb_rdata),
        .dbg_req(l_dbg_req), .dbg_we(l_dbg_we), .dbg_pc(l_dbg_pc), .dbg_slot(l_dbg_slot),
        .dbg_wdata(l_dbg_wdata), .dbg_rdata(dbg_rdata), .dbg_ack(dbg_ack & !cs_pc),
        .dbg_step(l_dbg_step),
        .raw_sel(l_raw_sel), .raw_req(l_raw_req), .raw_tx(l_raw_tx), .raw_ack(raw_ack & !f_raw_req),
        .raw_rx(raw_rx), .unlock(unlock_pulse),
        .req(sx_req), .we(b_we), .adr(b_adr[7:2]), .wdata(b_wdata), .ack(sx_ack),
        .rdata(sx_rdata), .irq(sx_irq)
    );
    assign cs_pc = cs == C_PC;

    // ================================================================
    // SYS and TIMER
    // ================================================================
    wire [9:0] boot_status = {awidth, 2'b00, started_sram, uart_wake, img_bad, img_valid,
                              addr_ok | trim_ok, mem_found};
    einfall_sys #(.REV(REV), .W(W[7:0])) u_sys (
        .clk(clk), .rst_n(sys_rst_n), .prst_n(cpu_rst_n),
        .req(sys_req), .tsel(t_tim), .we(b_we), .adr(b_adr[7:2]), .wdata(b_wdata),
        .ack(sys_ack), .rdata(sys_rdata),
        .irq_src({1'b0, werr, zuf_irq, wdt_irq, i2cm_irq, uart_irq, gpio_irq, sx_irq}),   // 7: Rasterfall
        .irq_ext(irq_ext), .irq_timer(irq_timer), .irq_soft(irq_soft),
        .rstcause(rstcause), .rstcause_clr(rstcause_clr), .swreset(swreset),
        .trim_load(cfg_load & trim_ok), .trim_in(cfg_trim), .trim(trim_unused), .clk_sel(clksel_unused),
        .ext_clk_ok(1'b0), .cpudiv(cpudiv),
        .boot_status(boot_status), .halt_req(halt | prog), .sleeping(sleeping)
    );

    wire [5:0] trim_unused;             // no trimmable oscillator in this build
    wire       clksel_unused;

    // ================================================================
    // WDT, CRC, GPIO, UART, PWM, I2CM, ZUFALL
    // ================================================================
    wire        wdt_irq, gpio_irq, uart_irq, i2cm_irq, zuf_irq, uart_wake;
    wire        a_wdt, a_crc, a_gpio, a_uart, a_pwm, a_i2cm, a_zuf;
    wire [31:0] r_wdt, r_crc, r_gpio, r_uart, r_pwm, r_i2cm, r_zuf;
    wire [5:0]  p_adr = b_adr[7:2];
    wire [1:0]  pin_s, pwm_o;
    wire        uart_rx_en, uart_tx, i2cm_scl_oe, i2cm_sda_oe;

    assign pq_ack = a_wdt | a_crc | a_gpio | a_uart | a_pwm | a_i2cm | a_zuf;
    assign pq_rdata = r_wdt | r_crc | r_gpio | r_uart | r_pwm | r_i2cm | r_zuf;   // 0 unless answering

    einfall_wdt u_wdt (
        .clk(clk), .rst_n(cpu_rst_n), .restart(1'b0), .pause(dbg_halt),
        .req(pq_req & t_wdt), .we(b_we), .adr(p_adr), .wdata(b_wdata),
        .ack(a_wdt), .rdata(r_wdt), .irq(wdt_irq), .bite(wdt_bite)
    );

    einfall_crcp u_crcp (
        .clk(clk), .rst_n(cpu_rst_n),
        .req(pq_req & t_crc & !boot_owns), .we(b_we), .adr(p_adr), .wdata(b_wdata),
        .ack(a_crc), .rdata(r_crc),
        .e_init(pc_init), .e_mode(pc_mode), .e_valid(pc_valid), .e_byte(pc_byte),
        .e_busy(crc_busy), .e_value(crc_value)
    );

    einfall_gpio u_gpio (
        .clk(clk), .rst_n(cpu_rst_n),
        .req(pq_req & t_gpio), .we(b_we), .adr(p_adr), .wdata(b_wdata),
        .ack(a_gpio), .rdata(r_gpio), .irq(gpio_irq),
        .pin_i(cd_i), .pin_oe(cd_oe), .pin_o(cd_o), .pin_pu(cd_pu), .pin_pd(cd_pd),
        .pin_s(pin_s),
        .uart_rx_en(uart_rx_en), .uart_tx(uart_tx),
        .i2cm_scl_oe(i2cm_scl_oe), .i2cm_sda_oe(i2cm_sda_oe), .pwm(pwm_o)
    );

    einfall_uart u_uart (
        .clk(clk), .rst_n(cpu_rst_n),
        .req(pq_req & t_uart), .we(b_we), .adr(p_adr), .wdata(b_wdata),
        .ack(a_uart), .rdata(r_uart), .irq(uart_irq),
        .rx_en(uart_rx_en), .listen(win_open), .rx(pin_s[0]), .tx(uart_tx), .wake(uart_wake)
    );

    einfall_pwm u_pwm (
        .clk(clk), .rst_n(cpu_rst_n),
        .req(pq_req & t_pwm), .we(b_we), .adr(p_adr), .wdata(b_wdata),
        .ack(a_pwm), .rdata(r_pwm), .pwm(pwm_o)
    );

    einfall_i2cm u_i2cm (
        .clk(clk), .rst_n(cpu_rst_n),
        .req(pq_req & t_i2cm), .we(b_we), .adr(p_adr), .wdata(b_wdata),
        .ack(a_i2cm), .rdata(r_i2cm), .irq(i2cm_irq),
        .scl_i(pin_s[0]), .sda_i(pin_s[1]), .scl_oe(i2cm_scl_oe), .sda_oe(i2cm_sda_oe)
    );

    generate if (ZUFALL != 0) begin : g_zuf
        einfall_zufall #(.DIV_BITS(ZDIV_BITS), .LOW_BITS(ZLOW_BITS)) u_zuf (
            .clk(clk), .arst_n(pad_rst_n), .rst_n(cpu_rst_n), .ro1(zro1), .ro2(zro2),
            .req(pq_req & t_zuf), .we(b_we), .adr(p_adr), .wdata(b_wdata),
            .ack(a_zuf), .rdata(r_zuf), .irq(zuf_irq)
        );
    end else begin : g_nozuf
        assign a_zuf = 1'b0; assign r_zuf = 32'd0; assign zuf_irq = 1'b0;
    end endgenerate
endmodule

`default_nettype wire
