/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 *
 * Machdyne BASIC on Angst Einfall (draft target).
 *
 * The program executes in place from the SPI memory; the filesystem lives
 * in the same memory after the image (SPI.PROTECT .. EF_MEM_SIZE), read and
 * written through the memory window. The hardware is the minimal Sechs
 * module; this file adds the rest of Sechs with the BASIC repository's
 * Sechs core (sechs.c): registers 0x09-0x7F come one byte at a time
 * through SECHS.XREG/XACK (FWREGS), and HALT/RUN come as events (SOFTCTL),
 * so HALT stops the BASIC program instead of the CPU. REG 0-15 are the
 * hardware program registers (SRAM 0x780, see link_basic.ld).
 *
 * Every wait is a sleep: the CPU stops, and the SPI memory is not read.
 */
#include <stdint.h>
#include "einfall.h"
#include "basic.h"
#include "sechs/sechs.h"

#ifndef EF_MEM_SIZE
#define EF_MEM_SIZE 32768u          /* bytes of SPI memory on the board */
#endif
#define TICKS_PER_MS 1000u          /* TIMER at its reset rate: 1 MHz */

static uint32_t fs_base, fs_size;
static uint8_t uart_awake, halted;
static volatile uint8_t addr_save;
static uint32_t cmd_len;

/* ---- UART console: C receives, D transmits ------------------------------ */

/* Received bytes go to a ring in the UART interrupt, so nothing is lost
 * while BASIC works; Ctrl-C empties it and stops a running program. */
#define RX_RING 64
static uint8_t rx_ring[RX_RING];
static volatile uint8_t rx_r, rx_w, rx_break;

static void uart_irq(void)
{
    while (UART_STAT & US_RXCNT) {
        uint8_t c = UART_DATA;
        if (c == 0x03) { rx_break = 1; rx_r = rx_w; continue; }
        if ((uint8_t)(rx_w - rx_r) < RX_RING) rx_ring[rx_w++ % RX_RING] = c;
    }
}

static void put_str(const char *s) { while (*s) hw_putc(*s++); }
static void pins_apply(void);

void hw_putc(char c)
{
    if (uart_awake) {
        while (!(UART_STAT & US_THRE))
            ;
        UART_DATA = (uint8_t)c;
    }
    if (sechs.con_active) sechs_putc(c);
}

/* ---- Sechs: firmware-served registers and events (interrupt) ------------ */

static void sechs_irq(void)
{
    uint32_t e = SECHS_EVENT;
    if (e & SX_XFER) {
        uint32_t x = SECHS_XREG;
        uint8_t reg = x, rd = (x >> 8) & 1, first = (x >> 9) & 1, b = x >> 16;
        uint32_t v = 0;
        if (first) { sechs_start(0); sechs_rx(reg); }
        if (rd) v = sechs_tx();
        else sechs_rx(b);
        if (reg == SR_INFO || reg == SR_CDATA) v |= 1u << 8;   /* ports */
        SECHS_XACK = v;                     /* releases SCL, clears XFER */
    }
    if (e & SX_STOP) sechs_stop(0);
    if (e & SX_ADDR) { sechs.addr = SECHS_ADDR; addr_save = 1; }
    if (e & SX_HALT) sechs.cmd = CMD_HALT;
    if (e & SX_RUN) sechs.cmd = CMD_RUN;
    SECHS_EVENT = e & (SX_STOP | SX_ADDR | SX_HALT | SX_RUN | SX_IDENT |
                       SX_TIMEOUT | SX_REGW);
}

void __attribute__((interrupt("machine"), aligned(4))) trap(void)
{
    uint32_t cause;
    __asm__ volatile ("csrr %0, mcause" : "=r"(cause));
    if (cause & 0x80000000u) {
        if (SYS_IRQ_PEND & EV_SECHS) sechs_irq();
        if (SYS_IRQ_PEND & EV_UART) uart_irq();
    }
    else SYS_SWRESET = 0x52535421;         /* an exception: start again */
}

/* sechs.c hooks */
void sechs_set_addr(uint8_t addr) { (void)addr; }   /* the hardware did it */
uint8_t *sechs_regs(void) { return basic_regs; }
static const char info_text[] = "fw=Machdyne BASIC\nmod=Angst Einfall\nlang=basic\n";
uint8_t sechs_info(uint8_t i) { return i < sizeof(info_text) - 1 ? info_text[i] : 0; }
void sechs_wait(void) { hw_delay_ms(2); }

/* STATUS, OK, FAULT for the hardware Sechs registers */
static uint8_t st_last = 0xFF;

static void status(void)
{
    if (basic_running) halted = 0;          /* a program runs: not halted */
    uint8_t fault = basic_prog_err == BASIC_E_BUS ? FAULT_BUS :
        basic_prog_err && basic_prog_err != BASIC_E_BREAK ? FAULT_PROGRAM : 0;
    uint8_t st = (halted ? SS_HALTED : 0) | (basic_running ? SS_RUNNING : 0) |
        ((uart_awake || sechs.con_active) ? SS_CONSOLE : 0) |
        (sechs.networked ? SS_NETWORKED : 0) | (fs_degraded() ? SS_DEGRADED : 0);
    st_last = st;
    SECHS_FAULT = fault;
    SECHS_STATUS = st;
    SECHS_OKFW = basic_cmd_err ? 0 : 1u << 4;
}

/* STATUS; HALT, RUN; a new address is made persistent */
static void service(void)
{
    uint8_t cmd = sechs.cmd;
    sechs.cmd = 0;
    status();
    if (addr_save) {                        /* configuration block: ADDR, ~ADDR */
        volatile uint8_t *cfg = (volatile uint8_t *)(EF_XIP + 0x10);
        addr_save = 0;
        cfg[0] = sechs.addr;
        cfg[1] = (uint8_t)~sechs.addr;
    }
    if (cmd == CMD_HALT) halted = 1;
    if (cmd == CMD_RUN) {
        halted = 0;
        status();
        if (!basic_running) basic_yield((uint8_t *)"RUN");
    }
}

/* ---- console lines --------------------------------------------------------- */

static void console_char(uint8_t c)
{
    hw_putc(c);                             /* echo */
    if (c == '\r' || c == '\n') {
        if (c == '\r') hw_putc('\n');
        basic_line[cmd_len] = '\0';
        cmd_len = 0;
        basic_yield((uint8_t *)basic_line);
    } else if (cmd_len < BASIC_LINE - 1) {
        basic_line[cmd_len++] = c;
    }
}

/* ---- time ------------------------------------------------------------------ */

static uint32_t now(void) { return TIMER_MTIME; }

void hw_delay_ms(uint16_t ms)
{
    uint32_t t0 = now(), n = (uint32_t)ms * TICKS_PER_MS;
    for (;;) {
        uint32_t d = now() - t0;
        if (d >= n) break;
        wait_event(EV_SECHS, n - d);        /* the interrupt serves the bus */
    }
}

int hw_break(void)
{
    if (sechs.cmd == CMD_HALT || sechs.con_break) {
        sechs.con_break = 0;
        service();
        return 1;
    }
    if (sechs.cmd || addr_save) service();
    else if (st_last != ((halted ? SS_HALTED : 0) | (basic_running ? SS_RUNNING : 0) |
                         (st_last & ~(SS_HALTED | SS_RUNNING))))
        status();                           /* a program started or stopped */
    if (rx_break && uart_awake) { rx_break = 0; return 1; }
    return 0;
}

/* ---- files: the module filesystem after the image ----------------------- */

int fs_media_read(uint32_t addr, uint8_t *buf, uint16_t len)
{
    if (addr + len > fs_size) return -1;
    const volatile uint8_t *p = (const volatile uint8_t *)(EF_XIP + fs_base + addr);
    while (len--) *buf++ = *p++;
    return 0;
}

int fs_media_prog(uint32_t addr, const uint8_t *buf, uint16_t len)
{
    if (addr + len > fs_size) return -1;
    volatile uint8_t *p = (volatile uint8_t *)(EF_XIP + fs_base + addr);
    while (len--) *p++ = *buf++;            /* WREN + WRITE by the hardware */
    return 0;
}

int hw_fformat(void) { return fs_format_default(fs_size); }

/* ---- pins: 1 A, 2 B (the Sechs bus), 3 C, 4 D ---------------------------- */

static uint8_t fn[2];

/* The console keeps C and D while a program does not use them: before it
 * is woken only C (listening), afterwards both. */
static void pins_apply(void)
{
    uint8_t c = fn[0], d = fn[1];
    if (c == FN_OFF) c = FN_UART;
    if (d == FN_OFF && uart_awake) d = FN_UART;
    GPIO_PULL = fn[0] == FN_OFF ? 1 : 0;    /* C idles high for the UART */
    GPIO_FUNC = GPIO_FN(c, d);
}

static void uart_wake(void)
{
    uart_awake = 1;
    pins_apply();
    put_str("///\r\n");
}

int hw_pin_mode(uint8_t pin, uint8_t mode)
{
    if (pin == 1 || pin == 2)
        return (mode == PM_NONE || mode == PM_IN || mode == PM_NET) ? 0 : HW_ERR_UNSUPPORTED;
    if (pin < 3 || pin > 4) return HW_ERR_UNSUPPORTED;
    uint8_t f;
    switch (mode) {
    case PM_NONE: f = FN_OFF;  break;
    case PM_IN:   f = FN_IN;   break;
    case PM_OD:   f = FN_OD;   break;
    case PM_PP:   f = FN_PP;   break;
    case PM_I2C:  f = FN_I2CM; break;
    case PM_UART: f = FN_UART; break;
    case PM_PWM:  f = FN_PWM;  break;
    default:      return HW_ERR_UNSUPPORTED;
    }
    fn[pin - 3] = f;
    pins_apply();
    return 0;
}

void hw_pin_write(uint8_t pin, uint8_t level)
{
    if (pin < 3 || pin > 4) return;
    uint32_t m = 1u << (pin - 3);
    GPIO_OUT = level ? (GPIO_OUT | m) : (GPIO_OUT & ~m);
}

uint8_t hw_pin_read(uint8_t pin)
{
    if (pin < 3 || pin > 4) return 1;
    return (GPIO_IN >> (pin - 3)) & 1;
}

int16_t hw_adc(uint8_t pin) { (void)pin; return -1; }
void hw_led(uint8_t on) { (void)on; }

void hw_pwm(uint8_t pin, uint16_t duty)
{
    uint32_t d = duty >= 1023 ? 1024 : duty;
    if (pin == 3) PWM_DUTYC = d;
    else if (pin == 4) PWM_DUTYD = d;
}

/* ---- local I2C master on C (SCL) and D (SDA) ---------------------------- */

int hw_i2c(uint8_t addr, const uint8_t *w, uint8_t wn, uint8_t *r, uint8_t rn)
{
    uint32_t s = 0;
    I2CM_DIV = 119;                         /* 100 kHz at 24 MHz */
    if (wn || !rn) {
        I2CM_DATA = addr << 1;
        s = i2cm_cmd(IC_START | IC_WRITE);
        while (!(s & (IS_NACK | IS_ARB)) && wn--) {
            I2CM_DATA = *w++;
            s = i2cm_cmd(IC_WRITE);
        }
    }
    if (!(s & (IS_NACK | IS_ARB)) && rn) {
        I2CM_DATA = (addr << 1) | 1;
        s = i2cm_cmd(IC_START | IC_WRITE);
        while (!(s & (IS_NACK | IS_ARB)) && rn--) {
            i2cm_cmd(IC_READ | (rn ? IC_ACK : 0));
            *r++ = I2CM_DATA;
        }
    }
    if (!(s & IS_ARB)) i2cm_cmd(IC_STOP);
    return (s & (IS_NACK | IS_ARB)) ? -1 : 0;
}

/* ---- start ------------------------------------------------------------------ */

int main(void)
{
    fs_base = (SPI_PROTECT + 0xFFu) & ~0xFFu;
    fs_size = EF_MEM_SIZE > fs_base ? EF_MEM_SIZE - fs_base : 0;

    sechs_init(SECHS_ADDR, CAP_FILES | CAP_UART_CON | CAP_I2C_CON);
    SECHS_CAPS = CAP_FILES | CAP_UART_CON | CAP_I2C_CON;
    UART_CTRL = 1 | 2;                      /* autobaud, receive event */

    __asm__ volatile ("csrw mtvec, %0" :: "r"((uint32_t)trap));
    SECHS_IEN = SX_XFER | SX_STOP | SX_ADDR | SX_HALT | SX_RUN;
    SECHS_CTRL = SC_FWREGS | SC_SOFTCTL;
    SYS_IRQ_EN = EV_SECHS | EV_UART;
    __asm__ volatile ("csrs mie, %0" :: "r"(1u << 11));
    __asm__ volatile ("csrs mstatus, %0" :: "r"(1u << 3));

    fs_mount(fs_size);
    uint8_t loaded = basic_boot();

    /* the hardware ran the boot window: a console wake there halts */
    pins_apply();
    if (SYS_BOOT & (1u << 4)) {
        halted = 1;
        uart_wake();
    }
    service();
    if (loaded && !halted) basic_yield((uint8_t *)"RUN");

    for (;;) {
        service();
        int c;
        while ((c = sechs_getc()) >= 0) console_char(c);
        while (rx_r != rx_w) {
            uint8_t ch = rx_ring[rx_r % RX_RING];
            rx_r++;
            if (uart_awake) console_char(ch);
            else if (ch == '\r' || ch == '\n') uart_wake();   /* wakes the console */
        }
        rx_break = 0;
        /* sleep; the interrupts fill the ring and serve the bus */
        __asm__ volatile ("csrc mstatus, %0" :: "r"(1u << 3));
        if (!sechs.cmd && !addr_save && rx_r == rx_w)
            wait_event(EV_SECHS | EV_UART, 0);
        __asm__ volatile ("csrs mstatus, %0" :: "r"(1u << 3));
    }
}
