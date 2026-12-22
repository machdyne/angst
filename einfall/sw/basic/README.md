# Machdyne BASIC on Angst Einfall (draft target)

Builds Machdyne BASIC (github.com/machdyne/basic, expected next to this
repository or given as `BASIC_DIR`) as an Einfall SPI memory image.

```
make BASIC_DIR=../../../../basic       # build/basic.img
make size                              # RAM left for the stack
```

- **Execute in place** from the SPI memory; data in SRAM below the Sechs
  program registers. BASIC's `REG 0`-`REG 15` are the hardware program
  registers (SRAM 0x780, `link_basic.ld`), so a master reads and writes
  them at any time.
- **Files**: the module filesystem in the same memory after the image
  (`SPI.PROTECT` to `MEM_SIZE`, default 32768), through the memory window;
  stores become WREN + WRITE in hardware.
- **Sechs**: the hardware is the minimal Sechs module. This target adds
  the rest with BASIC's Sechs core (`sechs/sechs.c`): registers 0x09-0x7F
  (INFO, console) arrive byte by byte through `SECHS.XREG`/`XACK`
  (`FWREGS`), HALT and RUN as events (`SOFTCTL`), so HALT stops the BASIC
  program and the console keeps working. A new address is written to the
  configuration block (image offset 0x10).
- **Consoles**: UART on C (RX) and D (TX) with autobaud; woken by a CR in
  the hardware boot window (the module then stays halted) or later; the
  I2C console through CIN/COUT/CDATA. Received bytes go to a ring in the
  UART interrupt.
- **Sleeping**: every wait is `SYS.SLEEP` (idle loop, `WAIT`, `SLEEP`), so
  the SPI memory is not read while BASIC waits.
- **Pins**: 3 (C) and 4 (D): IN, OD, PP, I2C (master), UART, PWM; the
  console keeps them while a program does not use them. 1 and 2 (A, B)
  are the Sechs bus. No ADC, no LED.
- `libc/`: the few C library functions BASIC needs.

Speed: executing from the SPI memory, a W = 1 CPU takes about 2600
clocks per received byte in the UART interrupt, so typed or pasted input
keeps up to 57600 Bd at 24 MHz; at W = 4 115200 Bd works. (Output is not
limited.) Moving the interrupt code to SRAM would raise this, at the cost
of stack.

RAM (Einfall has 2 KB, 128 bytes of it the program registers): BASIC's
1 KB program area, variables and buffers leave about 330 bytes of stack.

Tested in the SoC simulation (`make sim-soc` in `einfall/`, when the BASIC
repository is found): console wake, program lines, RUN, REG from the
master, INFO, FORMAT/SAVE/LOAD/LIST on the F-RAM, the I2C console, HALT
and RUN from the master while a program runs, address change kept in the
configuration block.
