// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// nudel_core: Nudel, a digit-serial RV32EC + Zicsr CPU.
//
// Datapath width W (1, 2, 4, 8 or 16 bits; default 1 = bit-serial).
// Every 32-bit operation is done as N = 32/W digit steps, least significant
// digit first, in "passes" of N cycles. Registers and the 32-bit CSRs live
// in a W-bit wide register file (nudel_regfile); PC, the address/immediate
// register ADR and the data register DAT are 32-bit shift registers that
// move one digit per cycle during a pass and are read in parallel by the
// buses.
//
// Instruction flow (cycles for W = 1 in brackets):
//   fetch      one or two 16-bit parcels on the instruction bus
//   decode     [1]  immediate into ADR, illegal-instruction check
//   pass 1     [1 + 32]  ALU / address / compare; PC += 2 or 4
//   finish     [1]  branch/jump target into PC, SLT result, CSR flops
//   memory     load or store on the data bus
//   pass 2     [1 + 32]  write-back from DAT (loads, shifts, CSR reads)
//
// Machine mode only. Traps: illegal instruction, ECALL, EBREAK, misaligned
// load/store, bus errors; interrupts MEI, MSI, MTI (priority in this order).
// CSRs: mstatus (MIE, MPIE; MPP reads 3), misa, mie, mtvec (direct mode
// only), mscratch, mepc, mcause, mtval (reads 0), mip, mvendorid, marchid,
// mimpid, mhartid, mconfigptr (read 0). Other CSRs and writes to read-only
// CSRs are illegal; there are no counters (no Zicntr).
//
// Debug port: while dbg_halt is 1 the core stops at the next instruction
// boundary (dbg_halted). Halted, it accepts register-file reads and writes
// (any slot, including mscratch/mepc/mtvec) and PC reads and writes, and
// dbg_step runs exactly one instruction (or trap entry). The SoC's boot
// logic uses the same port to set the entry address.
//
// Clock enable: with ce = 0 the core keeps its whole state, so a CPU clock
// divider is a ce that is 1 every 2^n cycles while the rest of the chip
// runs at the full clock. Inputs are sampled only in cycles with ce = 1:
// a bus ack/err (with its data) and the debug inputs must be held until
// such a cycle, and the pulses dbg_ack and retire last one enabled cycle.
//
// Buses (request held until a one-cycle ack; err in place of ack = fault):
//   instruction: 16-bit parcels. ibus_adr is the PC; ibus_cont = 1 asks
//                for the parcel after the previous one (PC + 2).
//   data:        32-bit, byte enables; dbus_adr is the full byte address,
//                store data is replicated over the byte lanes.

`timescale 1ns/1ps
`default_nettype none

module nudel_core #(
    parameter        W        = 1,           // 1, 2, 4, 8 or 16
    parameter [31:0] RESET_PC = 32'h0000_0000,
    // derived; do not override
    parameter        N        = 32 / W,
    parameter        CW       = (N > 1) ? $clog2(N) : 1
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        ce,            // clock enable: the core advances only
                                      // in cycles with ce = 1 (CPU clock
                                      // divider); bus responses are held
                                      // until such a cycle

    output reg         ibus_req,
    output wire [31:0] ibus_adr,
    output reg         ibus_cont,
    input  wire        ibus_ack,
    input  wire        ibus_err,
    input  wire [15:0] ibus_rdata,

    output reg         dbus_req,
    output reg         dbus_we,
    output wire [31:0] dbus_adr,
    output reg  [3:0]  dbus_be,
    output reg  [31:0] dbus_wdata,
    input  wire        dbus_ack,
    input  wire        dbus_err,
    input  wire [31:0] dbus_rdata,

    input  wire        irq_ext,       // MEIP
    input  wire        irq_timer,     // MTIP
    input  wire        irq_soft,      // MSIP
    output wire        sleep,         // in WFI

    input  wire        dbg_halt,
    output wire        dbg_halted,
    input  wire        dbg_step,
    input  wire        dbg_req,       // one cycle, while halted
    input  wire        dbg_we,
    input  wire        dbg_pc,        // 1 = PC, 0 = register-file slot
    input  wire [4:0]  dbg_slot,
    input  wire [31:0] dbg_wdata,
    output wire [31:0] dbg_rdata,
    output reg         dbg_ack,

    output reg         retire         // one cycle per completed instruction or trap entry
);
    // ------------------------------------------------------------------
    // constants
    // ------------------------------------------------------------------
    localparam [3:0] S_BOUND = 4'd0, S_HALT = 4'd1, S_F0   = 4'd2, S_F1  = 4'd3,
                     S_DEC   = 4'd4, S_PREP = 4'd5, S_EXEC = 4'd6, S_FIN = 4'd7,
                     S_MEM   = 4'd8, S_WFI  = 4'd9;
    localparam [2:0] PS_P1 = 3'd0, PS_WB = 3'd1, PS_TRAP = 3'd2, PS_MRET = 3'd3,
                     PS_DBGR = 3'd4, PS_DBGW = 3'd5;
    localparam [4:0] SL_MSCRATCH = 5'd16, SL_MEPC = 5'd17, SL_MTVEC = 5'd18;
    /* verilator lint_off WIDTHTRUNC */
    localparam [CW-1:0] LAST = N - 1;
    /* verilator lint_on WIDTHTRUNC */

    localparam [6:0] OP_LOAD = 7'b0000011, OP_STORE = 7'b0100011, OP_IMM  = 7'b0010011,
                     OP_OP   = 7'b0110011, OP_LUI   = 7'b0110111, OP_AUIPC = 7'b0010111,
                     OP_JAL  = 7'b1101111, OP_JALR  = 7'b1100111, OP_BR   = 7'b1100011,
                     OP_SYS  = 7'b1110011, OP_FENCE = 7'b0001111;

    // ------------------------------------------------------------------
    // state
    // ------------------------------------------------------------------
    reg [3:0]    state;
    reg [2:0]    pass;
    reg [CW-1:0] cnt;
    reg [31:0]   pc, adr, dat, ir;
    reg          cins;            // current instruction is compressed
    reg          ca, cp, ct;      // carries: ALU, PC increment, branch target
    reg          ne, lt;          // compare results
    reg          adv;             // PC already advanced (trap: mepc = pc - ilen)
    reg          step;            // single step granted
    reg [4:0]    dslot;

    // flop CSRs
    reg          st_mie, st_mpie;
    reg          ie_msie, ie_mtie, ie_meie;
    reg          mc_int;
    reg [3:0]    mc_code;

    assign ibus_adr   = pc;
    assign dbus_adr   = adr;
    assign sleep      = state == S_WFI;
    assign dbg_halted = state == S_HALT;
    assign dbg_rdata  = dbg_pc ? pc : dat;

    // ------------------------------------------------------------------
    // decode (combinational from IR)
    // ------------------------------------------------------------------
    wire [6:0]  opc = ir[6:0];
    wire [2:0]  f3  = ir[14:12];
    wire [4:0]  rd  = ir[11:7];
    wire [4:0]  rs1 = ir[19:15];
    wire [4:0]  rs2 = ir[24:20];
    wire [11:0] csr = ir[31:20];

    wire is_load  = opc == OP_LOAD;
    wire is_store = opc == OP_STORE;
    wire is_imm   = opc == OP_IMM;
    wire is_op    = opc == OP_OP;
    wire is_lui   = opc == OP_LUI;
    wire is_auipc = opc == OP_AUIPC;
    wire is_jal   = opc == OP_JAL;
    wire is_jalr  = opc == OP_JALR;
    wire is_br    = opc == OP_BR;
    wire is_sys   = opc == OP_SYS;

    wire is_alu   = is_imm | is_op;
    wire is_shift = is_alu & (f3[1:0] == 2'b01);
    wire is_slt   = is_alu & (f3[2:1] == 2'b01);
    wire is_csr   = is_sys & (f3[1:0] != 2'b00);
    wire is_ecall = ir == 32'h00000073;
    wire is_ebrk  = ir == 32'h00100073;
    wire is_mret  = ir == 32'h30200073;
    wire is_wfi   = ir == 32'h10500073;

    // funct7: 0000000, or 0100000 for SUB (OP only), SRA/SRAI
    wire f7_ok = (ir[31:25] == 7'b0000000) |
                 (ir[31:25] == 7'b0100000 & f3 == 3'b101) |
                 (ir[31:25] == 7'b0100000 & f3 == 3'b000 & is_op);
    wire alu_sub = (is_op & f3 == 3'b000 & ir[30]) | is_slt | is_br;

    // CSRs
    wire csr_mstatus = csr == 12'h300;
    wire csr_misa    = csr == 12'h301;
    wire csr_mie     = csr == 12'h304;
    wire csr_mcause  = csr == 12'h342;
    wire csr_mip     = csr == 12'h344;
    wire csr_zero    = csr == 12'h343 | (csr >= 12'hF11 & csr <= 12'hF15);
    wire [4:0] csr_slot = csr == 12'h340 ? SL_MSCRATCH :
                          csr == 12'h341 ? SL_MEPC     :
                          csr == 12'h305 ? SL_MTVEC    : 5'd0;
    wire csr_ram   = csr_slot != 5'd0;
    wire csr_valid = csr_ram | csr_mstatus | csr_misa | csr_mie | csr_mcause |
                     csr_mip | csr_zero;
    wire csr_wr    = (f3[1:0] == 2'b01) | (rs1 != 5'd0);
    wire csr_bad   = !csr_valid | (csr[11:10] == 2'b11 & csr_wr);

    // writes rd at all (rd = x0 is filtered by the register file)
    wire wr_rd = is_alu | is_lui | is_auipc | is_jal | is_jalr | is_load | is_csr;
    wire u_rs1 = is_alu | is_load | is_store | is_br | is_jalr | (is_csr & !f3[2]);
    wire u_rs2 = is_op | is_store | is_br;

    reg legal;
    always @(*) begin
        case (opc)
        OP_LOAD:  legal = f3 != 3'b011 & f3[2:1] != 2'b11;
        OP_STORE: legal = f3[2] == 1'b0 & f3 != 3'b011;
        OP_IMM:   legal = !is_shift | f7_ok;
        OP_OP:    legal = f7_ok;
        OP_LUI, OP_AUIPC, OP_JAL: legal = 1'b1;
        OP_JALR:  legal = f3 == 3'b000;
        OP_BR:    legal = f3[2:1] != 2'b01;
        OP_FENCE: legal = f3[2:1] == 2'b00;
        OP_SYS:   legal = is_csr ? !csr_bad : (f3 == 3'b000 & (is_ecall | is_ebrk | is_mret | is_wfi));
        default:  legal = 1'b0;
        endcase
        // RV32E: x16..x31 do not exist
        if ((wr_rd & rd[4]) | (u_rs1 & rs1[4]) | (u_rs2 & rs2[4])) legal = 1'b0;
    end

    reg [31:0] imm;
    always @(*) begin
        if (is_store)              imm = {{20{ir[31]}}, ir[31:25], ir[11:7]};
        else if (is_br)            imm = {{19{ir[31]}}, ir[31], ir[7], ir[30:25], ir[11:8], 1'b0};
        else if (is_lui | is_auipc) imm = {ir[31:12], 12'd0};
        else if (is_jal)           imm = {{11{ir[31]}}, ir[31], ir[19:12], ir[20], ir[30:21], 1'b0};
        else if (is_csr)           imm = {27'd0, rs1};
        else                       imm = {{20{ir[31]}}, ir[31:20]};
    end

    // flop CSR value and pending interrupts
    reg [31:0] csr_par;
    always @(*) begin
        csr_par = 32'd0;
        if (csr_mstatus) csr_par = {19'd0, 2'b11, 3'd0, st_mpie, 3'd0, st_mie, 3'd0};
        if (csr_misa)    csr_par = 32'h4000_0014;              // MXL 1, C, E
        if (csr_mie)     csr_par = {20'd0, ie_meie, 3'd0, ie_mtie, 3'd0, ie_msie, 3'd0};
        if (csr_mcause)  csr_par = {mc_int, 27'd0, mc_code};
        if (csr_mip)     csr_par = {20'd0, irq_ext, 3'd0, irq_timer, 3'd0, irq_soft, 3'd0};
    end

    wire ip_e = irq_ext & ie_meie, ip_s = irq_soft & ie_msie, ip_t = irq_timer & ie_mtie;
    wire wake = ip_e | ip_s | ip_t;
    wire irq  = st_mie & wake;
    wire [3:0] irq_code = ip_e ? 4'd11 : ip_s ? 4'd3 : 4'd7;

    // ------------------------------------------------------------------
    // RVC expansion
    // ------------------------------------------------------------------
    wire [31:0] rvc_x;
    nudel_rvc u_rvc (.c(ibus_rdata), .x(rvc_x));

    // ------------------------------------------------------------------
    // register file
    // ------------------------------------------------------------------
    reg  [4:0]    ra_slot, rb_slot, w_slot;
    reg  [CW-1:0] w_dig;
    reg           w_en;
    reg  [W-1:0]  w_d;
    wire [W-1:0]  qa, qb;
    wire [CW-1:0] r_dig = (state == S_EXEC) ? cnt + 1'b1 : {CW{1'b0}};

    nudel_regfile #(.W(W)) u_rf (
        .clk(clk), .en(ce),
        .a_slot(ra_slot), .a_dig(r_dig), .a_q(qa),
        .b_slot(rb_slot), .b_dig(r_dig), .b_q(qb),
        .we(w_en), .w_slot(w_slot), .w_dig(w_dig), .w_d(w_d)
    );

    // ------------------------------------------------------------------
    // digit datapath
    // ------------------------------------------------------------------
    wire [W-1:0] pc_d  = pc[W-1:0];
    wire [W-1:0] imm_d = adr[W-1:0];

    // ALU
    wire [W-1:0] a_d   = is_auipc ? pc_d : is_lui ? {W{1'b0}} : qa;
    wire [W-1:0] b_raw = (is_op | is_br) ? qb : imm_d;
    wire [W-1:0] b_d   = alu_sub ? ~b_raw : b_raw;
    wire [W:0]   a_sum = {1'b0, a_d} + {1'b0, b_d} + {{W{1'b0}}, ca};
    reg  [W-1:0] alu_d;
    always @(*)
        case (is_alu ? f3 : 3'b000)
        3'b100:  alu_d = a_d ^ b_raw;
        3'b110:  alu_d = a_d | b_raw;
        3'b111:  alu_d = a_d & b_raw;
        default: alu_d = a_sum[W-1:0];
        endcase

    // PC increment: +ilen in pass 1; in trap entry -ilen if the PC had
    // already been advanced, else 0
    reg  [W-1:0] inc_d;
    integer j;
    always @(*)
        for (j = 0; j < W; j = j + 1) begin
            if (pass == PS_TRAP)
                inc_d[j] = adv & (cins ? (cnt * W + j >= 1) : (cnt * W + j >= 2));
            else
                inc_d[j] = cins ? (cnt * W + j == 1) : (cnt * W + j == 2);
        end
    wire [W:0] p_sum = {1'b0, pc_d} + {1'b0, inc_d} + {{W{1'b0}}, cp};
    wire [W:0] t_sum = {1'b0, pc_d} + {1'b0, imm_d} + {{W{1'b0}}, ct};

    // CSR new digit (RAM-backed CSRs)
    wire [W-1:0] csr_src = f3[2] ? imm_d : qa;
    reg  [W-1:0] csr_new;
    always @(*)
        case (f3[1:0])
        2'b01:   csr_new = csr_src;
        2'b10:   csr_new = qb | csr_src;
        default: csr_new = qb & ~csr_src;
        endcase

    // write-back extraction from DAT (loads, shifts, CSR reads)
    wire [5:0] ld_off  = {1'b0, adr[1:0], 3'b000};
    wire [5:0] ld_size = f3[1] ? 6'd32 : f3[0] ? 6'd16 : 6'd8;
    wire [4:0] shamt   = adr[4:0];
    reg  [6:0] x_off;               // signed
    reg  [6:0] x_lim;
    reg        x_fill;
    always @(*) begin
        if (is_load) begin
            x_off  = {1'b0, ld_off};
            x_lim  = {1'b0, ld_off} + {1'b0, ld_size};
            x_fill = !f3[2] & (f3[0] ? dat[{adr[1], 4'b1111}] : dat[{adr[1:0], 3'b111}]);
        end else if (is_shift) begin
            x_off  = f3[2] ? {2'b00, shamt} : -{2'b00, shamt};
            x_lim  = 7'd32;
            x_fill = ir[30] & dat[31];
        end else begin
            x_off  = 7'd0;
            x_lim  = 7'd32;
            x_fill = 1'b0;
        end
    end

    reg [W-1:0] ext_d;
    reg [6:0]   xi;
    integer k;
    always @(*)
        for (k = 0; k < W; k = k + 1) begin
            /* verilator lint_off WIDTHTRUNC */
            /* verilator lint_off WIDTHEXPAND */
            xi = cnt * W + k + x_off;          // modulo 128: bit 6 = negative
            /* verilator lint_on WIDTHEXPAND */
            /* verilator lint_on WIDTHTRUNC */
            if (xi[6])                         ext_d[k] = 1'b0;     // below bit 0
            else if (xi >= x_lim)              ext_d[k] = x_fill;   // above the value
            else                               ext_d[k] = dat[xi[4:0]];
        end

    // write mask: mepc[0] and mtvec[1:0] are always 0
    function [W-1:0] wmask;
        input [4:0]    slot;
        input [CW-1:0] dig;
        integer m;
        begin
            for (m = 0; m < W; m = m + 1)
                wmask[m] = !((slot == SL_MEPC  && dig * W + m == 0) ||
                             (slot == SL_MTVEC && dig * W + m <= 1));
        end
    endfunction

    // ------------------------------------------------------------------
    // register file ports
    // ------------------------------------------------------------------
    reg [W-1:0] wd_raw;
    always @(*) begin
        ra_slot = {1'b0, rs1[3:0]};
        rb_slot = {1'b0, rs2[3:0]};
        w_slot  = {1'b0, rd[3:0]};
        w_dig   = cnt;
        w_en    = 1'b0;
        wd_raw  = {W{1'b0}};
        case (pass)
        PS_P1: begin
            if (is_csr) begin
                rb_slot = csr_slot;
                w_slot  = csr_slot;
                wd_raw  = csr_new;
                w_en    = state == S_EXEC & csr_ram;
            end else begin
                wd_raw  = (is_jal | is_jalr) ? p_sum[W-1:0] : is_slt ? {W{1'b0}} : alu_d;
                w_en    = state == S_EXEC & wr_rd & !is_load & !is_shift;
            end
            if (state == S_FIN) begin       // SLT / SLTU result in digit 0
                w_slot = {1'b0, rd[3:0]};
                w_dig  = {CW{1'b0}};
                wd_raw = {{(W-1){1'b0}}, lt};
                w_en   = is_slt;
            end
        end
        PS_WB: begin
            wd_raw = ext_d;
            w_en   = state == S_EXEC;
        end
        PS_TRAP: begin
            rb_slot = SL_MTVEC;
            w_slot  = SL_MEPC;
            wd_raw  = p_sum[W-1:0];
            w_en    = state == S_EXEC;
        end
        PS_MRET:  rb_slot = SL_MEPC;
        PS_DBGR:  rb_slot = dslot;
        default: begin                       // PS_DBGW
            w_slot = dslot;
            wd_raw = dat[W-1:0];
            w_en   = state == S_EXEC;
        end
        endcase
        w_d = wd_raw & wmask(w_slot, w_dig);
    end

    // ------------------------------------------------------------------
    // misaligned access, store lanes
    // ------------------------------------------------------------------
    wire misal = (f3[1:0] == 2'b01 & adr[0]) | (f3[1:0] == 2'b10 & adr[1:0] != 2'b00);
    wire last  = cnt == LAST;
    wire taken = f3[2] ? (lt ^ f3[0]) : (!ne ^ f3[0]);

    // ------------------------------------------------------------------
    // control
    // ------------------------------------------------------------------
    task trap;                              // enter trap handler
        input        intr;
        input [3:0]  code;
        input        advanced;
        begin
            mc_int  <= intr;
            mc_code <= code;
            adv     <= advanced;
            st_mpie <= st_mie;
            st_mie  <= 1'b0;
            pass    <= PS_TRAP;
            state   <= S_PREP;
        end
    endtask

    always @(posedge clk or negedge rst_n)
        if (!rst_n) begin
            state <= S_BOUND; pass <= PS_P1; cnt <= {CW{1'b0}};
            pc <= RESET_PC; adr <= 32'd0; dat <= 32'd0; ir <= 32'd0;
            cins <= 1'b0; ca <= 1'b0; cp <= 1'b0; ct <= 1'b0; ne <= 1'b0; lt <= 1'b0;
            adv <= 1'b0; step <= 1'b0; dslot <= 5'd0;
            st_mie <= 1'b0; st_mpie <= 1'b0;
            ie_msie <= 1'b0; ie_mtie <= 1'b0; ie_meie <= 1'b0;
            mc_int <= 1'b0; mc_code <= 4'd0;
            ibus_req <= 1'b0; ibus_cont <= 1'b0;
            dbus_req <= 1'b0; dbus_we <= 1'b0; dbus_be <= 4'd0; dbus_wdata <= 32'd0;
            dbg_ack <= 1'b0; retire <= 1'b0;
        end else if (ce) begin
            dbg_ack <= 1'b0;
            retire  <= 1'b0;
            case (state)
            // ---------------- instruction boundary ----------------
            S_BOUND:
                if (dbg_halt && !step)
                    state <= S_HALT;
                else begin
                    step <= 1'b0;
                    if (irq) begin
                        trap(1'b1, irq_code, 1'b0);
                    end else begin
                        ibus_req  <= 1'b1;
                        ibus_cont <= 1'b0;
                        state     <= S_F0;
                    end
                end

            S_HALT:
                if (!dbg_halt)
                    state <= S_BOUND;
                else if (dbg_step) begin
                    step  <= 1'b1;
                    state <= S_BOUND;
                end else if (dbg_req) begin
                    if (dbg_pc) begin
                        if (dbg_we) pc <= {dbg_wdata[31:1], 1'b0};
                        dbg_ack <= 1'b1;
                    end else begin
                        dslot <= dbg_slot;
                        if (dbg_we) dat <= dbg_wdata;
                        pass  <= dbg_we ? PS_DBGW : PS_DBGR;
                        state <= S_PREP;
                    end
                end

            // ---------------- fetch ----------------
            S_F0:
                if (ibus_err) begin
                    ibus_req <= 1'b0;
                    trap(1'b0, 4'd1, 1'b0);
                end else if (ibus_ack) begin
                    if (ibus_rdata[1:0] == 2'b11) begin
                        ir[15:0]  <= ibus_rdata;
                        ibus_cont <= 1'b1;
                        state     <= S_F1;
                    end else begin
                        ir       <= rvc_x;
                        cins     <= 1'b1;
                        ibus_req <= 1'b0;
                        state    <= S_DEC;
                    end
                end
            S_F1:
                if (ibus_err) begin
                    ibus_req <= 1'b0;
                    trap(1'b0, 4'd1, 1'b0);
                end else if (ibus_ack) begin
                    ir[31:16] <= ibus_rdata;
                    cins      <= 1'b0;
                    ibus_req  <= 1'b0;
                    state     <= S_DEC;
                end

            // ---------------- decode ----------------
            S_DEC:
                if (!legal)
                    trap(1'b0, 4'd2, 1'b0);
                else if (is_ecall)
                    trap(1'b0, 4'd11, 1'b0);
                else if (is_ebrk)
                    trap(1'b0, 4'd3, 1'b0);
                else begin
                    adr   <= imm;
                    pass  <= is_mret ? PS_MRET : PS_P1;
                    state <= S_PREP;
                end

            // ---------------- passes ----------------
            S_PREP: begin
                cnt   <= {CW{1'b0}};
                ca    <= alu_sub;
                cp    <= 1'b0;
                ct    <= 1'b0;
                ne    <= 1'b0;
                state <= S_EXEC;
            end

            S_EXEC: begin
                cnt <= cnt + 1'b1;
                case (pass)
                PS_P1: begin
                    ca <= a_sum[W];
                    cp <= p_sum[W];
                    ct <= t_sum[W];
                    ne <= ne | (a_d != b_raw);
                    if (last) lt <= (is_br ? f3[1] : f3[0]) ? !a_sum[W] :
                                    (a_d[W-1] ^ b_raw[W-1]) ? a_d[W-1] : a_sum[W-1];
                    pc  <= {p_sum[W-1:0], pc[31:W]};
                    if (is_br | is_jal)
                        adr <= {t_sum[W-1:0], adr[31:W]};
                    else if (is_jalr | is_load | is_store)
                        adr <= {a_sum[W-1:0], adr[31:W]};
                    else if (is_shift)
                        adr <= {b_raw, adr[31:W]};
                    else if (is_csr)
                        adr <= {csr_src, adr[31:W]};
                    else                                 // immediate: rotate
                        adr <= {imm_d, adr[31:W]};
                    dat <= {(is_shift ? qa : qb), dat[31:W]};
                end
                PS_TRAP: begin
                    cp <= p_sum[W];
                    pc <= {qb, pc[31:W]};
                end
                PS_MRET:
                    pc <= {qb, pc[31:W]};
                PS_DBGR:
                    dat <= {qb, dat[31:W]};
                PS_DBGW:
                    dat <= {dat[W-1:0], dat[31:W]};
                default: ;                       // PS_WB: DAT is read in place
                endcase
                if (last) begin
                    case (pass)
                    PS_P1:   state <= S_FIN;
                    PS_DBGR, PS_DBGW: begin
                        dbg_ack <= 1'b1;
                        state   <= S_HALT;
                    end
                    PS_MRET: begin
                        st_mie  <= st_mpie;
                        st_mpie <= 1'b1;
                        retire  <= 1'b1;
                        state   <= S_BOUND;
                    end
                    default: begin               // PS_WB, PS_TRAP
                        retire <= 1'b1;
                        state  <= S_BOUND;
                    end
                    endcase
                end
            end

            S_FIN: begin
                state <= S_BOUND;
                if ((is_br && taken) || is_jal || is_jalr)
                    pc <= {adr[31:1], 1'b0};
                if (is_load || is_store) begin
                    if (misal)
                        trap(1'b0, is_store ? 4'd6 : 4'd4, 1'b1);
                    else begin
                        dbus_req   <= 1'b1;
                        dbus_we    <= is_store;
                        dbus_be    <= f3[1] ? 4'b1111 :
                                      f3[0] ? (adr[1] ? 4'b1100 : 4'b0011) :
                                              (4'b0001 << adr[1:0]);
                        dbus_wdata <= f3[1] ? dat : f3[0] ? {2{dat[15:0]}} : {4{dat[7:0]}};
                        state      <= S_MEM;
                    end
                end else if (is_shift || is_csr) begin
                    if (is_csr && !csr_ram) begin
                        dat <= csr_par;
                        if (f3[1:0] == 2'b01 || rs1 != 5'd0) begin
                            // new = W: src, S: old | src, C: old & ~src (adr = src)
                            if (csr_mstatus) begin
                                st_mie  <= f3[1:0] == 2'b01 ? adr[3] : f3[1:0] == 2'b10 ? st_mie  | adr[3] : st_mie  & ~adr[3];
                                st_mpie <= f3[1:0] == 2'b01 ? adr[7] : f3[1:0] == 2'b10 ? st_mpie | adr[7] : st_mpie & ~adr[7];
                            end
                            if (csr_mie) begin
                                ie_msie <= f3[1:0] == 2'b01 ? adr[3]  : f3[1:0] == 2'b10 ? ie_msie | adr[3]  : ie_msie & ~adr[3];
                                ie_mtie <= f3[1:0] == 2'b01 ? adr[7]  : f3[1:0] == 2'b10 ? ie_mtie | adr[7]  : ie_mtie & ~adr[7];
                                ie_meie <= f3[1:0] == 2'b01 ? adr[11] : f3[1:0] == 2'b10 ? ie_meie | adr[11] : ie_meie & ~adr[11];
                            end
                            if (csr_mcause) begin
                                mc_int  <= f3[1:0] == 2'b01 ? adr[31]  : f3[1:0] == 2'b10 ? mc_int  | adr[31]  : mc_int  & ~adr[31];
                                mc_code <= f3[1:0] == 2'b01 ? adr[3:0] : f3[1:0] == 2'b10 ? mc_code | adr[3:0] : mc_code & ~adr[3:0];
                            end
                        end
                    end
                    pass  <= PS_WB;
                    state <= S_PREP;
                end else if (is_wfi) begin
                    state <= S_WFI;
                end else
                    retire <= 1'b1;
            end

            S_MEM:
                if (dbus_err) begin
                    dbus_req <= 1'b0;
                    trap(1'b0, dbus_we ? 4'd7 : 4'd5, 1'b1);
                end else if (dbus_ack) begin
                    dbus_req <= 1'b0;
                    if (dbus_we) begin
                        retire <= 1'b1;
                        state  <= S_BOUND;
                    end else begin
                        dat   <= dbus_rdata;
                        pass  <= PS_WB;
                        state <= S_PREP;
                    end
                end

            S_WFI:
                if (wake || dbg_halt) begin
                    retire <= 1'b1;
                    state  <= S_BOUND;
                end

            default: state <= S_BOUND;
            endcase
        end
endmodule

`default_nettype wire
