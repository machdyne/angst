/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 *
 * einfall.h: Angst Einfall registers and the basic helpers. Draft: follows
 * the draft datasheet. Every wait should be a sleep (wait_event,
 * sleep_ticks): lower power, and no reads of the SPI memory while waiting.
 */
#ifndef EINFALL_H
#define EINFALL_H

#include <stdint.h>

#define EF_REG(a) (*(volatile uint32_t *)(a))

/* address map */
#define EF_SRAM        0x00000000u
#define EF_PROGREGS    ((volatile uint8_t *)0x00000780u)  /* Sechs 0x80-0xFF */
#define EF_XIP         0x20000000u

/* SYS */
#define SYS_ID         EF_REG(0x40000000u)
#define SYS_REV        EF_REG(0x40000004u)
#define SYS_RSTCAUSE   EF_REG(0x40000008u)
#define SYS_SWRESET    EF_REG(0x4000000Cu)
#define SYS_IRQ_PEND   EF_REG(0x40000010u)
#define SYS_IRQ_EN     EF_REG(0x40000014u)
#define SYS_CLK        EF_REG(0x40000018u)
#define SYS_BOOT       EF_REG(0x4000001Cu)
#define SYS_WAKE       EF_REG(0x40000020u)
#define SYS_TIMEOUT    EF_REG(0x40000024u)
#define SYS_SLEEP      EF_REG(0x40000028u)

/* event / interrupt source bits (IRQ_PEND, IRQ_EN, WAKE, SLEEP result) */
#define EV_SECHS       (1u << 0)
#define EV_GPIO        (1u << 1)
#define EV_UART        (1u << 2)
#define EV_I2CM        (1u << 3)
#define EV_WDT         (1u << 4)
#define EV_ZUFALL      (1u << 5)
#define EV_SPI         (1u << 6)
#define EV_TIMER       (1u << 8)      /* mtime >= mtimecmp */
#define EV_TIMEOUT     (1u << 16)     /* SLEEP result only */
#define EV_MASTER      (1u << 17)     /* SLEEP result only: HALT/PROGRAM */

/* TIMER */
#define TIMER_MTIME    EF_REG(0x40000200u)
#define TIMER_MTIMEH   EF_REG(0x40000204u)
#define TIMER_CMP      EF_REG(0x40000208u)
#define TIMER_CMPH     EF_REG(0x4000020Cu)
#define TIMER_MSIP     EF_REG(0x40000210u)
#define TIMER_TICKINC  EF_REG(0x40000214u)

/* SECHS (firmware side) */
#define SECHS_CAPS     EF_REG(0x40000100u)
#define SECHS_STATUS   EF_REG(0x40000104u)
#define SECHS_FAULT    EF_REG(0x40000108u)
#define SECHS_OKFW     EF_REG(0x4000010Cu)
#define SECHS_CTRL     EF_REG(0x40000110u)
#define SECHS_EVENT    EF_REG(0x40000114u)
#define SECHS_IEN      EF_REG(0x40000118u)
#define SECHS_WRANGE   EF_REG(0x4000011Cu)
#define SECHS_XREG     EF_REG(0x40000120u)
#define SECHS_XACK     EF_REG(0x40000124u)
#define SECHS_ADDR     EF_REG(0x40000128u)
#define SX_REGW        (1u << 0)
#define SX_XFER        (1u << 1)
#define SX_ADDR        (1u << 2)
#define SX_IDENT       (1u << 3)
#define SX_TIMEOUT     (1u << 4)
#define SX_STOP        (1u << 5)
#define SX_HALT        (1u << 6)      /* SOFTCTL: a master sent HALT */
#define SX_RUN         (1u << 7)      /* SOFTCTL: a master sent RUN */
#define SC_FWREGS      (1u << 0)      /* SECHS_CTRL */
#define SC_SOFTCTL     (1u << 1)
#define SS_HALTED      (1u << 1)      /* SECHS_STATUS (from firmware) */
#define SS_RUNNING     (1u << 2)
#define SS_CONSOLE     (1u << 3)
#define SS_NETWORKED   (1u << 4)
#define SS_DEGRADED    (1u << 6)

/* SPI memory */
#define SPI_STAT       EF_REG(0x40000400u)
#define SPI_PROTECT    EF_REG(0x40000404u)
#define SPI_RAWCTL     EF_REG(0x40000408u)
#define SPI_RAWDATA    EF_REG(0x4000040Cu)
#define SPI_RDCNT      EF_REG(0x40000410u)

/* watchdog */
#define WDT_KICK       EF_REG(0x40000300u)
#define WDT_CFG        EF_REG(0x40000304u)
#define WDT_COUNT      EF_REG(0x40000308u)
#define WDT_KEY        0x4B49434Bu        /* "KICK" */
#define WDT_CFGKEY     0x57440000u        /* CFG writes: key in bits 31:16 */

/* CRC */
#define CRC_CTRL       EF_REG(0x40000500u)
#define CRC_DATA8      EF_REG(0x40000504u)
#define CRC_DATA32     EF_REG(0x40000508u)
#define CRC_VALUE      EF_REG(0x4000050Cu)

/* GPIO and pin functions (bit 0 / field 0 = C, bit 1 / field 1 = D) */
#define GPIO_FUNC      EF_REG(0x40000600u)
#define GPIO_PULL      EF_REG(0x40000604u)
#define GPIO_OUT       EF_REG(0x40000608u)
#define GPIO_IN        EF_REG(0x4000060Cu)
#define GPIO_IEDGE     EF_REG(0x40000610u)
#define GPIO_IFLAG     EF_REG(0x40000614u)
#define FN_OFF 0
#define FN_IN 1
#define FN_PP 2
#define FN_OD 3
#define FN_UART 4
#define FN_I2CM 5
#define FN_PWM 6
#define GPIO_FN(c, d)  ((c) | ((d) << 4))

/* UART */
#define UART_DATA      EF_REG(0x40000700u)
#define UART_STAT      EF_REG(0x40000704u)
#define UART_BAUD      EF_REG(0x40000708u)
#define UART_CTRL      EF_REG(0x4000070Cu)
#define US_RXCNT       0xFu
#define US_TXBUSY      (1u << 4)
#define US_THRE        (1u << 5)
#define US_OVR         (1u << 6)
#define US_FERR        (1u << 7)
#define US_MEAS        (1u << 8)

/* PWM */
#define PWM_DIV        EF_REG(0x40000800u)
#define PWM_DUTYC      EF_REG(0x40000804u)
#define PWM_DUTYD      EF_REG(0x40000808u)

/* I2C master */
#define I2CM_DIV       EF_REG(0x40000900u)
#define I2CM_CMD       EF_REG(0x40000904u)
#define I2CM_DATA      EF_REG(0x40000908u)
#define I2CM_STAT      EF_REG(0x4000090Cu)
#define IC_START       (1u << 0)
#define IC_WRITE       (1u << 1)
#define IC_READ        (1u << 2)
#define IC_STOP        (1u << 3)
#define IC_ACK         (1u << 4)
#define IS_BUSY        (1u << 0)
#define IS_DONE        (1u << 1)
#define IS_NACK        (1u << 2)
#define IS_ARB         (1u << 3)
#define IS_BUS         (1u << 4)

/* Angst Zufall */
#define ZUF_ID         EF_REG(0x40000A00u)
#define ZUF_VERSION    EF_REG(0x40000A04u)
#define ZUF_STATUS     EF_REG(0x40000A08u)
#define ZUF_COMMAND    EF_REG(0x40000A0Cu)
#define ZUF_CONFIG     EF_REG(0x40000A10u)
#define ZUF_DATA       EF_REG(0x40000A20u)
#define ZUF_STAT       EF_REG(0x40000A24u)
#define ZUF_CTRL       EF_REG(0x40000A28u)
#define ZS_READY       (1u << 6)
#define ZS_FAULT       (1u << 7)
#define ZS_OVR         (1u << 8)

/* Sleep until one of the events in mask, or ticks timer ticks
 * (0 = no limit). Returns what ended the sleep. */
static inline uint32_t wait_event(uint32_t mask, uint32_t ticks)
{
    SYS_WAKE = mask;
    SYS_TIMEOUT = ticks;
    return SYS_SLEEP;
}

/* Sleep for ticks timer ticks (1 MHz after calibration). */
static inline void sleep_ticks(uint32_t ticks)
{
    while (ticks && !(wait_event(0, ticks) & EV_TIMEOUT))
        ;
}

/* One I2C master command (IC_* bits); sleeps until it is done.
 * Returns STAT (IS_NACK, IS_ARB). */
static inline uint32_t i2cm_cmd(uint32_t cmd)
{
    uint32_t s;
    I2CM_CMD = cmd;
    while (!((s = I2CM_STAT) & IS_DONE))
        wait_event(EV_I2CM, 0);
    I2CM_STAT = IS_DONE | IS_ARB;
    return s;
}

/* Divide the CPU clock by 2^n (n = 0..7); peripherals keep the full clock. */
static inline void cpu_div(unsigned n)
{
    SYS_CLK = (SYS_CLK & ~(7u << 12)) | ((n & 7u) << 12);
}

#endif
