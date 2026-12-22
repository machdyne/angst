/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 *
 * Einfall SoC test program (tb_soc.v). Built twice: executing in place
 * from SPI memory, and (-DSRAM_ONLY) loaded into SRAM by the loader.
 * Results in the Sechs program registers:
 *   0x80  0xA5 when done      0x81  failed checks
 *   0x82  SPI bytes read during a 200-tick sleep (XIP build)
 *   0x90 -> 0x91  echo service: 0x91 = 0x90 + 1, sleeping between requests
 */
#include <stdint.h>
#include "einfall.h"

static volatile uint8_t *const R = EF_PROGREGS - 0x80;   /* R[0x80] = reg 0x80 */
static unsigned fails;
static volatile uint32_t trap_cause;

static void check(int ok) { if (!ok) fails++; }

static uint32_t crc32(const uint8_t *p, int n)
{
    uint32_t c = 0xFFFFFFFF;
    while (n--) {
        c ^= *p++;
        for (int k = 0; k < 8; k++)
            c = (c >> 1) ^ (0xEDB88320 & -(c & 1));
    }
    return ~c;
}

/* trap handler: records mcause, skips the faulting instruction */
void __attribute__((interrupt("machine"), aligned(4))) trap(void)
{
    uint32_t cause, epc;
    __asm__ volatile ("csrr %0, mcause" : "=r"(cause));
    __asm__ volatile ("csrr %0, mepc" : "=r"(epc));
    trap_cause = cause;
    epc += ((*(volatile uint16_t *)epc & 3) == 3) ? 4 : 2;
    __asm__ volatile ("csrw mepc, %0" :: "r"(epc));
}

int main(void)
{
    static const char msg[] = "123456789";

    __asm__ volatile ("csrw mtvec, %0" :: "r"((uint32_t)trap));

    check(SYS_ID == 0x4541534C);
    check(crc32((const uint8_t *)msg, 9) == 0xCBF43926);
    check((SYS_REV & 0xFF00) != 0);                 /* reports W */

    /* the timer runs */
    uint32_t t0 = TIMER_MTIME;
    for (volatile int i = 0; i < 20; i++) ;
    check(TIMER_MTIME != t0);

    /* sleep with a timeout */
    uint32_t r0 = SPI_RDCNT;
    t0 = TIMER_MTIME;
    uint32_t why = wait_event(0, 200);
    uint32_t t1 = TIMER_MTIME;
    uint32_t r1 = SPI_RDCNT;
    check(why & EV_TIMEOUT);
    check(t1 - t0 >= 200);
#ifndef SRAM_ONLY
    R[0x82] = (r1 - r0) > 255 ? 255 : (r1 - r0);
    check(r1 - r0 < 32);                            /* nothing read while asleep */
    check(SYS_BOOT & 4);                            /* image valid */

    /* write data to the SPI memory beyond the image, read it back */
    volatile uint32_t *d = (volatile uint32_t *)(EF_XIP + 0x6000);
    d[0] = 0x12345678;
    d[1] = 0xCAFEF00D;
    ((volatile uint8_t *)d)[9] = 0x5A;
    check(d[0] == 0x12345678);
    check(((volatile uint8_t *)d)[9] == 0x5A);
    check((d[1] & 0xFFFF00FF) == 0xCAFE000D);

    /* the image is write protected: store access fault */
    trap_cause = 0;
    *(volatile uint32_t *)(EF_XIP + 0x40) = 0;
    check(trap_cause == 7);
#else
    (void)r0; (void)r1;
    check(!(SYS_BOOT & 4));                         /* no image */
#endif

    /* bus error on an unmapped address */
    trap_cause = 0;
    (void)*(volatile uint32_t *)0x30000000;
    check(trap_cause == 5);

    /* CPU clock divider: same results, slower */
    cpu_div(3);
    check(crc32((const uint8_t *)msg, 9) == 0xCBF43926);
    cpu_div(0);

    R[0x81] = fails;
    R[0x80] = 0xA5;

    /* echo service, sleeping between requests */
    SECHS_IEN = SX_REGW;
    for (;;) {
        why = wait_event(EV_SECHS, 0);
        if (SECHS_EVENT & SX_REGW) {
            SECHS_EVENT = SX_REGW | SX_STOP;
            R[0x91] = R[0x90] + 1;
        }
    }
}
