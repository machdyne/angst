/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 *
 * Einfall SoC peripheral tests (tb_soc.v), executing in place.
 *   -DTEST_CD    C/D on the test bench: CRC, GPIO, pulls, edges, PWM,
 *                UART with autobaud (wake character in the boot window),
 *                watchdog reset
 *   -DTEST_I2CM  C/D on the Sechs bus: the I2C master talks to the chip's
 *                own Sechs slave; GPIO edge interrupt from SCL
 *   -DTEST_ZUF   Zufall: CLEAR, healthy, collected words
 * Program registers: 0x80 = 0xA5 when done, 0x81 failed checks (0x82 the
 * first failed check), 0x84 phase for the test bench, 0x88 test bench
 * acknowledge, 0x8F = 0xAA after a watchdog reset.
 */
#include <stdint.h>
#include "einfall.h"

static volatile uint8_t *const R = EF_PROGREGS - 0x80;
static unsigned fails, nchk;

static void check(int ok)
{
    nchk++;
    if (!ok && !fails++) R[0x82] = nchk;
}

static void tb_phase(unsigned p)         /* tell the test bench, wait for 0x88 = p */
{
    R[0x84] = p;
    SECHS_EVENT = SX_REGW | SX_STOP;
    while (R[0x88] != p)
        wait_event(EV_SECHS, 0), SECHS_EVENT = SX_REGW | SX_STOP;
}

#ifdef TEST_CD
static int uart_getc(void)
{
    while (!(UART_STAT & US_RXCNT))
        wait_event(EV_UART, 0);
    return UART_DATA;
}

static void uart_putc(int c)
{
    while (!(UART_STAT & US_THRE))
        ;
    UART_DATA = c;
}
#endif

int main(void)
{
    SECHS_IEN = SX_REGW;

#ifdef TEST_CD
    if (SYS_RSTCAUSE & 4) {                 /* after the watchdog reset */
        SYS_RSTCAUSE = 4;
        R[0x8F] = 0xAA;
        for (;;) wait_event(0, 0);
    }

    /* wake character in the boot window: 57600 Bd at 25 MHz = 434 clocks */
    check(SYS_BOOT & (1u << 4));
    uint32_t b = UART_BAUD;
    check(b >= 433 * 16 && b <= 435 * 16);
    check((UART_STAT & US_RXCNT) == 0);     /* not stored */

    /* watchdog defaults */
    check((WDT_CFG & 0xFF) == 0x0D);
    WDT_KICK = WDT_KEY;
    check(WDT_COUNT == 0);

    /* CRC */
    static const char msg[] = "123456789";
    CRC_CTRL = 0;
    for (int i = 0; i < 9; i++) CRC_DATA8 = msg[i];
    check(CRC_VALUE == 0xCBF43926);
    CRC_CTRL = 0;
    CRC_DATA32 = 0x34333231; CRC_DATA32 = 0x38373635; CRC_DATA8 = '9';
    check(CRC_VALUE == 0xCBF43926);
    CRC_CTRL = 1;
    for (int i = 0; i < 9; i++) CRC_DATA8 = msg[i];
    check(CRC_VALUE == 0x29B1);             /* CRC-16/CCITT-FALSE */

    /* GPIO: pulls (nothing else drives C/D now) */
    GPIO_FUNC = GPIO_FN(FN_IN, FN_IN);
    GPIO_PULL = 2 | (1 << 2);               /* C down, D up */
    sleep_ticks(2);
    check((GPIO_IN & 3) == 2);
    GPIO_PULL = 1 | (2 << 2);
    sleep_ticks(2);
    check((GPIO_IN & 3) == 1);

    /* edges: C push-pull, D open drain with pull-up */
    GPIO_PULL = 1 << 2;
    GPIO_OUT = 3;
    GPIO_FUNC = GPIO_FN(FN_PP, FN_OD);
    GPIO_IEDGE = 2 | (1 << 2);              /* C falling, D rising */
    GPIO_IFLAG = 3;
    GPIO_OUT = 0;                           /* C falls, D pulled low */
    sleep_ticks(1);
    check((GPIO_IN & 3) == 0);
    check(GPIO_IFLAG == 1);
    check(SYS_IRQ_PEND & EV_GPIO);
    GPIO_OUT = 2;                           /* D released: rises */
    sleep_ticks(1);
    check(GPIO_IFLAG == 3);
    GPIO_IFLAG = 3;
    check(GPIO_IFLAG == 0 && !(SYS_IRQ_PEND & EV_GPIO));

    /* PWM: the test bench measures C = 25 %, D = 75 % */
    PWM_DIV = 0;
    PWM_DUTYC = 256;
    PWM_DUTYD = 768;
    GPIO_FUNC = GPIO_FN(FN_PWM, FN_PWM);
    tb_phase(1);
    GPIO_FUNC = 0;

    /* UART: echo c + 1, three characters, the last two at a new rate */
    GPIO_PULL = 1;                          /* RX idles high */
    GPIO_FUNC = GPIO_FN(FN_UART, FN_UART);
    UART_CTRL = 1 | 2;                      /* AUTO, receive interrupt (wakes) */
    R[0x84] = 2;
    for (int i = 0; i < 3; i++)
        uart_putc(uart_getc() + 1);
    while (UART_STAT & US_TXBUSY)
        ;
    b = UART_BAUD;
    check(b >= 399 * 16 && b <= 401 * 16);
    check(UART_STAT & US_MEAS);
    check(!(UART_STAT & (US_OVR | US_FERR)));
#endif

#ifdef TEST_I2CM
    /* C/D share the Sechs bus: talk to our own Sechs slave at 0x0C */
    GPIO_IEDGE = 2;                         /* SCL falling */
    GPIO_IFLAG = 3;
    I2CM_DIV = 15;                          /* ~390 kHz at 25 MHz */
    GPIO_FUNC = GPIO_FN(FN_I2CM, FN_I2CM);
    check(!(I2CM_STAT & IS_BUS));
    /* write 0x5A to program register 0x90 */
    I2CM_DATA = 0x0C << 1;
    check(!(i2cm_cmd(IC_START | IC_WRITE) & (IS_NACK | IS_ARB)));
    check(I2CM_STAT & IS_BUS);
    I2CM_DATA = 0x90; check(!(i2cm_cmd(IC_WRITE) & IS_NACK));
    I2CM_DATA = 0x5A; check(!(i2cm_cmd(IC_WRITE | IC_STOP) & IS_NACK));
    check(R[0x90] == 0x5A);
    check(!(I2CM_STAT & IS_BUS));
    check(GPIO_IFLAG & 1);
    /* read SIG0, SIG1 */
    I2CM_DATA = 0x0C << 1; i2cm_cmd(IC_START | IC_WRITE);
    I2CM_DATA = 0x00;      i2cm_cmd(IC_WRITE);
    I2CM_DATA = (0x0C << 1) | 1; i2cm_cmd(IC_START | IC_WRITE);
    i2cm_cmd(IC_READ | IC_ACK);
    check(I2CM_DATA == 'S');
    i2cm_cmd(IC_READ | IC_STOP);
    check(I2CM_DATA == '6');
    /* nobody at 0x55 */
    I2CM_DATA = 0x55 << 1;
    check(i2cm_cmd(IC_START | IC_WRITE | IC_STOP) & IS_NACK);
    GPIO_FUNC = 0;
#endif

#ifdef TEST_ZUF
    check(ZUF_ID == 0x41);
    ZUF_CONFIG = 0x10;                      /* FWIN = 1: 10.5-42 MHz */
    ZUF_COMMAND = 0x01;                     /* CLEAR */
    for (int i = 0; i < 200 && ZUF_STATUS != 0xC1; i++)
        sleep_ticks(100);
    check(ZUF_STATUS == 0xC1);
    ZUF_CTRL = 1 | 4;                       /* collect, interrupt */
    uint32_t w[3];
    for (int i = 0; i < 3; i++) {
        while (!(ZUF_STAT & ZS_READY))
            wait_event(EV_ZUFALL, 0);
        w[i] = ZUF_DATA;
    }
    check(w[0] != w[1] && w[1] != w[2] && w[0] != w[2]);
    check(w[0] != 0 && w[0] != 0xFFFFFFFF);
    check(!(ZUF_STAT & ZS_FAULT));
#endif

    R[0x81] = fails;
    R[0x80] = 0xA5;

#ifdef TEST_CD
    /* watchdog: shortest timeout, no kicks; sleeping does not stop it */
    WDT_CFG = WDT_CFGKEY | 1;               /* enable, n = 0: 2^20 clocks */
#endif
    for (;;)
        wait_event(0, 0);
}
