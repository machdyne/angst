/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 *
 * Gateware check: prints a line on the UART (D) every second, without a
 * console wake, at 115200 Bd from a 24 MHz clock; echoes what it receives
 * on C. Sleeps between lines.
 */
#include <stdint.h>
#include "einfall.h"

static void putc_(int c)
{
    while (!(UART_STAT & US_THRE))
        ;
    UART_DATA = c;
}

static void puts_(const char *s) { while (*s) putc_(*s++); }

static void hex(uint32_t v)
{
    for (int i = 28; i >= 0; i -= 4) putc_("0123456789abcdef"[(v >> i) & 15]);
}

int main(void)
{
    UART_CTRL = 2;                          /* no autobaud, receive event */
    UART_BAUD = 3333;                       /* 208.3 clocks: 115200 at 24 MHz */
    GPIO_PULL = 1;
    GPIO_FUNC = GPIO_FN(FN_UART, FN_UART);
    puts_("\r\nAngst Einfall: ID ");
    hex(SYS_ID);
    puts_(" REV ");
    hex(SYS_REV);
    puts_(" BOOT ");
    hex(SYS_BOOT);
    puts_("\r\n");
    for (uint32_t n = 0;; n++) {
        puts_("tick ");
        hex(n);
        puts_("\r\n");
        uint32_t t0 = TIMER_MTIME;
        while (TIMER_MTIME - t0 < 1000000) {
            wait_event(EV_UART, 1000000 - (TIMER_MTIME - t0));
            while (UART_STAT & US_RXCNT) putc_(UART_DATA);
        }
    }
}
