# Nudel CPU core

**Draft. Nudel is the CPU of Angst Einfall; the name may change.**

Nudel is a small digit-serial RISC-V core of our own design: RV32EC +
Zicsr, machine mode only. It processes every 32-bit value as N = 32/W
digits of W bits, least significant digit first. W is a build parameter
(1, 2, 4, 8 or 16), so the trade between area and speed can be made later
without changing the design. The default, W = 1, is bit-serial.

Source: `rtl/nudel/` (`nudel_core.v`, `nudel_regfile.v`, `nudel_rvc.v`),
plain Verilog-2005.

## Instruction set

* **RV32E:** the base integer instructions with 16 registers (x0..x15).
  Encodings that name x16..x31 are illegal instructions.
* **C:** all RV32C instructions. Reserved encodings and those that need
  F/D or RV64 are illegal.
* **Zicsr:** CSRRW, CSRRS, CSRRC and their immediate forms.
* FENCE and FENCE.I execute as no-ops (no caches in the core).
* WFI waits until an enabled interrupt is pending (`mie & mip`), even
  while `mstatus.MIE` is clear, or until the debug port halts the core.
* No M extension, no counters (Zicntr), no user mode.

## CSRs

| CSR | Address | Contents |
|---|---|---|
| mstatus | 0x300 | MIE (bit 3), MPIE (bit 7); MPP (12:11) reads 3 |
| misa | 0x301 | 0x40000014 (MXL 32, C, E); writes ignored |
| mie | 0x304 | MSIE (3), MTIE (7), MEIE (11) |
| mtvec | 0x305 | handler address; direct mode only (bits 1:0 read 0) |
| mscratch | 0x340 | 32-bit scratch |
| mepc | 0x341 | exception PC (bit 0 reads 0) |
| mcause | 0x342 | bit 31 interrupt, bits 3:0 code |
| mtval | 0x343 | reads 0 |
| mip | 0x344 | MSIP (3), MTIP (7), MEIP (11), read-only (from the SoC) |
| mvendorid, marchid, mimpid, mhartid, mconfigptr | 0xF11–0xF15 | read 0 |

Any other CSR, and a write to a read-only CSR (0xC00–0xFFF), raises an
illegal-instruction exception.

## Traps

| mcause | Cause | mepc |
|---|---|---|
| 1 | instruction access fault (bus error on fetch) | faulting PC |
| 2 | illegal instruction | instruction |
| 3 | EBREAK, C.EBREAK | instruction |
| 4, 6 | misaligned load, store | instruction |
| 5, 7 | load, store access fault (bus error) | instruction |
| 11 | ECALL | instruction |
| 0x8000000B, 0x80000003, 0x80000007 | machine external, software, timer interrupt (priority in this order) | next instruction |

Misaligned loads and stores always trap; misaligned instruction fetch
cannot happen (16-bit instruction alignment). There is a single interrupt
level; interrupts are taken between instructions.

## How it works

The 16 general registers and the three 32-bit CSRs (mscratch, mepc, mtvec)
are kept in one register file of W-bit words, `{slot, digit}` addressed,
with two synchronous read ports and one write port. On an FPGA it becomes
block RAM, in silicon flip-flops. The few single-bit CSR fields (mstatus,
mie, mcause) are flip-flops.

Three 32-bit shift registers carry everything else: **PC**, **ADR**
(immediate in, address or jump target out) and **DAT** (store data, shift
operand, load data, CSR value, debug data). They move one digit per cycle
during a pass and are read in parallel by the buses. Three W-bit adders
work on each digit: the ALU (rs1 or PC with rs2 or the immediate), PC +
instruction length, and PC + offset for branch and jump targets.

An instruction runs as:

| Step | Cycles | What happens |
|---|---|---|
| fetch | bus | one 16-bit parcel, or two for a 32-bit instruction; C instructions are expanded to their 32-bit form |
| decode | 1 | immediate into ADR; illegal-instruction, ECALL and EBREAK checks |
| pass 1 | 1 + N | ALU result into rd, address or target into ADR, compare, PC + length |
| finish | 1 | taken branch or jump: PC from ADR; SLT result; CSR flip-flop update |
| memory | bus | load or store (loads and stores only) |
| pass 2 | 1 + N | write-back from DAT (loads, shifts, CSR reads) |

Shifts and load results come out of one extraction unit that reads DAT at
a bit offset (shift amount or byte lane) with zero or sign fill, so
there is no barrel shifter. Trap entry and MRET are passes that move mtvec
or mepc into the PC digit by digit.

### Measured speed

The C test program (`sim/test/cprog.c`, GCC `-Os`, 30,198 instructions)
with zero-wait-state memory:

| W | Cycles | Cycles per instruction |
|---|---|---|
| 1 | 1,315,738 | 43.6 |
| 2 | 766,250 | 25.4 |
| 4 | 491,506 | 16.3 |
| 8 | 354,134 | 11.7 |
| 16 | 285,448 | 9.5 |

At W = 1 and a 24 MHz clock that is about 0.55 million instructions per
second, before the cost of fetching from SPI memory.

### Size

`make nudel-size`: Yosys `synth_ice40` for the core alone (an estimate
before place and route; it varies by a few LUTs between Yosys runs):

| W | LUT4 | Carry | Flip-flops | Block RAM |
|---|---|---|---|---|
| 1 | 812 | 48 | 231 | 2 |
| 2 | 885 | 57 | 231 | 2 |
| 4 | 973 | 77 | 233 | 2 |
| 8 | 1129 | 118 | 239 | 2 |
| 16 | 1399 | 206 | 253 | 2 |

The RVC expander accounts for about 150 LUT4. Nothing has been optimized
for area yet.

## Interfaces

All signals are in the `clk` domain; `rst_n` is an asynchronous reset.

**Clock enable.** The core advances only in cycles with `ce = 1`; with
`ce = 0` it keeps its whole state, register file included. The SoC's CPU
clock divider is a `ce` that is 1 every 2ⁿ cycles, while the peripherals
keep the full clock. Inputs are sampled only in enabled cycles: a bus
`ack`/`err` (with its data) and the debug inputs must be held until such a
cycle, and `dbg_ack` and `retire` last one enabled cycle. The tests run
with `--cediv N` to check this (`ce` every N cycles).

**Instruction bus.** `ibus_req` is held until a one-cycle `ibus_ack` (or
`ibus_err`) returns `ibus_rdata[15:0]`. `ibus_adr` is the PC of the
instruction; `ibus_cont = 1` asks for the parcel after the previous one
(PC + 2, second half of a 32-bit instruction), so sequential memory such as
SPI execute-in-place can simply continue.

**Data bus.** `dbus_req` is held until a one-cycle `dbus_ack` (or
`dbus_err`). `dbus_adr` is the full byte address, `dbus_be` the byte
enables; store data is replicated over the byte lanes. Loads return all
32 bits of the word.

On both buses the core changes its request on the clock edge that ends
the ack cycle: the next cycle may carry a new request, so an ack must not
be repeated for the same one.

**Interrupts.** `irq_ext`, `irq_timer`, `irq_soft` (level, from the SoC)
appear in mip. `sleep` is high during WFI.

**Debug port.** While `dbg_halt` is 1 the core stops at the next
instruction boundary and raises `dbg_halted`. Halted, a one-cycle
`dbg_req` reads or writes (`dbg_we`) the PC (`dbg_pc = 1`) or a register-
file slot (`dbg_slot`: 0..15 = x0..x15, 16 mscratch, 17 mepc, 18 mtvec);
`dbg_ack` marks completion and `dbg_rdata` holds read data. `dbg_step`
runs exactly one instruction (or trap entry) and halts again. Releasing
`dbg_halt` resumes. The SoC uses the same port at boot: the core is held
halted, the loader sets the entry PC, then releases it.

`retire` pulses once per completed instruction or trap entry.

## Verification

`make sim` (from `einfall/`) runs, for W = 1, 2, 4, 8 and 16:

* the **debug-port test** (halt from reset, register, mscratch, x0 and PC
  access, single step, resume);
* the test programs in `sim/test/` on the RTL and on the reference model
  `tools/nudel_iss.py`, an instruction-set simulator written from the RISC-V
  specifications (it executes compressed instructions directly rather than
  expanding them). The PC of every fetched instruction, the signature
  memory and the final registers must match. `traps.S` covers every trap,
  interrupts, WFI and the CSRs with known answers; `cprog.c` runs
  compiler-generated code.

`make sim-arch ARCH_TEST=<dir>` adds the RISC-V architecture tests
(github.com/riscv-non-isa/riscv-arch-test, tag 3.9.1: rv32e_m E, C and
privilege, 81 programs). Besides the comparison with the reference model,
every result is checked against the value expected by the test generator,
which also checks the reference model. All tests pass at every width.

The memory model in `sim/tb_nudel.v` inserts random wait states on both
buses, and `--cediv N` runs every test with the clock enable active only
every N cycles. It has not been verified formally (riscv-formal) yet.

Tools: Icarus Verilog, Verilator (lint), GCC for RISC-V
(`riscv64-unknown-elf-gcc`, `-march=rv32ec_zicsr -mabi=ilp32e`).

## Clean room

Nudel was written from the RISC-V specifications only, without reference
to other bit-serial RISC-V cores.
