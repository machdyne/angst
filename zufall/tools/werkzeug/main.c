// Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
// Angst is released under the LDOL; see LICENSE.md.
//
// Zufall capture firmware for the Machdyne Werkzeug (RP2040).
//
// Captures the raw Zufall bit stream (OUT sampled on every STROBE edge by a
// PIO state machine), watches FAULT, and talks to Zufall over I2C. The host
// side is tools/zufall_capture.py over USB CDC (/dev/ttyACM*).
//
// Wiring (Werkzeug IO header -> Zufall), straight across for Winzig J2:
//   pin 1  GPIO0  OUT
//   pin 2  GPIO1  STROBE
//   pin 3  GPIO2  FAULT   (internal pull-up: a missing device reads as FAULT)
//   pin 4  GPIO3  SCL     (software I2C, internal pull-ups, ~50 kHz)
//   pin 5  GPIO4  SDA
//   pin 6  GPIO5  CRESET  (optional, open drain; Winzig: CRESET pad, for the
//                          restart test)
//   pin 9  GND    GND
// The two boards are powered separately; connect the grounds only.
//
// Protocol (lines in, ASCII lines or framed binary out):
//   info                one line: ID, VERSION, STATUS, CONFIG, FAULT, bit rate
//   read R / write R V  register access (hex or decimal); reply "OK ..." / "ERR ..."
//   clear               COMMAND = 0x01
//   cap N               capture N bits
//   restart K N         K times: pulse CRESET, wait for FAULT low, capture N bits
// Captures are sent as frames: 'B' len_lo len_hi <len bytes> (bits packed
// MSB first, the last byte zero-padded), closed by 'E' followed by a text line
//   "bits=<n> faults=<n> overflow=<n> timeout=<0|1>\n"
// A restart run that never sees FAULT low is closed by 'E' with bits=0 timeout=1.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "pico/stdlib.h"
#include "pico/multicore.h"
#include "hardware/pio.h"
#include "hardware/sync.h"
#include "capture.pio.h"

#define PIN_OUT     0
#define PIN_STROBE  1
#define PIN_FAULT   2
#define PIN_SCL     3
#define PIN_SDA     4
#define PIN_CRESET  5
#define PIN_LED_G   20      // active low
#define PIN_LED_R   21      // active low

#define ZUFALL_ADDR  0x15
#define I2C_HALF_US 10      // ~50 kHz SCL

#define RING_WORDS  16384   // 64 KiB = 524288 bits, ~30 s at 16.7 kbit/s
#define TIMEOUT_US  3000000 // no bit for this long ends a capture

static PIO pio = pio0;
static uint sm;
static uint prog_offset;

// ring buffer, filled by core 1 from the PIO RX FIFO
static uint32_t ring[RING_WORDS];
static volatile uint32_t ring_head, ring_tail;
static volatile uint32_t n_overflow, n_faults;
static volatile bool fault_last;

// ---------------------------------------------------------------- core 1

static void core1_main(void) {
    const uint32_t stall = 1u << (PIO_FDEBUG_RXSTALL_LSB + sm);
    for (;;) {
        if (!pio_sm_is_rx_fifo_empty(pio, sm)) {
            uint32_t w = pio_sm_get(pio, sm);
            uint32_t h = ring_head, n = (h + 1) % RING_WORDS;
            if (n == ring_tail) {
                n_overflow++;
            } else {
                ring[h] = w;
                __dmb();
                ring_head = n;
            }
        }
        if (pio->fdebug & stall) {      // RX FIFO was full: bits were lost
            pio->fdebug = stall;
            n_overflow++;
        }
        bool f = gpio_get(PIN_FAULT);
        if (f && !fault_last) n_faults++;
        fault_last = f;
    }
}

// ---------------------------------------------------------------- capture SM

static void sm_stop(void) {
    pio_sm_set_enabled(pio, sm, false);
    pio_sm_clear_fifos(pio, sm);
}

// Start at the edge after the current STROBE level, so that no old bit is taken.
static void sm_start(void) {
    sm_stop();
    busy_wait_us_32(20);             // let core 1 finish a word already taken
    pio_sm_restart(pio, sm);
    pio->fdebug = 1u << (PIO_FDEBUG_RXSTALL_LSB + sm);
    ring_tail = ring_head;
    n_overflow = 0;
    n_faults = 0;
    fault_last = gpio_get(PIN_FAULT);
    uint entry = gpio_get(PIN_STROBE) ? zufall_capture_offset_fall : zufall_capture_offset_rise;
    pio_sm_exec(pio, sm, pio_encode_jmp(prog_offset + entry));
    pio_sm_set_enabled(pio, sm, true);
}

static void sm_init(void) {
    prog_offset = pio_add_program(pio, &zufall_capture_program);
    sm = pio_claim_unused_sm(pio, true);
    pio_sm_config c = zufall_capture_program_get_default_config(prog_offset);
    sm_config_set_in_pins(&c, PIN_OUT);
    sm_config_set_in_shift(&c, false, true, 32);      // shift left, autopush
    sm_config_set_fifo_join(&c, PIO_FIFO_JOIN_RX);
    pio_gpio_init(pio, PIN_OUT);
    pio_gpio_init(pio, PIN_STROBE);
    pio_sm_set_consecutive_pindirs(pio, sm, PIN_OUT, 2, false);
    gpio_disable_pulls(PIN_OUT);
    gpio_disable_pulls(PIN_STROBE);
    pio_sm_init(pio, sm, prog_offset, &c);
}

// ---------------------------------------------------------------- output

static void out_bytes(const void *p, size_t n) {
    fwrite(p, 1, n, stdout);
}

static void send_frame(const uint8_t *p, uint16_t n) {
    uint8_t h[3] = { 'B', (uint8_t)(n & 0xff), (uint8_t)(n >> 8) };
    out_bytes(h, 3);
    out_bytes(p, n);
}

// Capture 'bits' bits and stream them as frames. Returns the number captured.
static uint32_t capture_stream(uint32_t bits, bool *timed_out) {
    uint8_t buf[256];
    size_t nb = 0;
    uint32_t done = 0;
    absolute_time_t last = get_absolute_time();
    *timed_out = false;

    while (done < bits) {
        if (ring_tail == ring_head) {
            if (absolute_time_diff_us(last, get_absolute_time()) > TIMEOUT_US) {
                *timed_out = true;
                break;
            }
            tight_loop_contents();
            continue;
        }
        uint32_t w = ring[ring_tail];
        __dmb();
        ring_tail = (ring_tail + 1) % RING_WORDS;
        last = get_absolute_time();

        uint32_t take = bits - done < 32 ? bits - done : 32;
        for (int i = 0; i < 4 && take > (uint32_t)(i * 8); i++) {
            uint8_t b = (uint8_t)(w >> (24 - 8 * i));
            uint32_t valid = take - i * 8;
            if (valid < 8) b &= (uint8_t)(0xff << (8 - valid));
            buf[nb++] = b;
            if (nb == sizeof buf) { send_frame(buf, nb); nb = 0; }
        }
        done += take;
    }
    sm_stop();
    if (nb) send_frame(buf, nb);
    return done;
}

static void send_end(uint32_t bits, bool timed_out) {
    char line[96];
    int n = snprintf(line, sizeof line, "Ebits=%lu faults=%lu overflow=%lu timeout=%d\n",
                     (unsigned long)bits, (unsigned long)n_faults,
                     (unsigned long)n_overflow, timed_out ? 1 : 0);
    out_bytes(line, n);
    fflush(stdout);
}

// ---------------------------------------------------------------- software I2C
// Open drain: a line is driven low (output, value 0) or released (input,
// pulled up).

static inline void line_low(uint pin) { gpio_set_dir(pin, GPIO_OUT); }
static inline void line_rel(uint pin) { gpio_set_dir(pin, GPIO_IN); }
static inline void i2c_wait(void)     { busy_wait_us_32(I2C_HALF_US); }

static void i2c_init_pins(void) {
    uint pins[2] = { PIN_SCL, PIN_SDA };
    for (int i = 0; i < 2; i++) {
        gpio_init(pins[i]);
        gpio_put(pins[i], 0);
        gpio_pull_up(pins[i]);
        line_rel(pins[i]);
    }
}

// Bus recovery: clock out a target that holds SDA low, then STOP.
static void i2c_recover(void) {
    line_rel(PIN_SDA);
    for (int i = 0; i < 9 && !gpio_get(PIN_SDA); i++) {
        line_low(PIN_SCL); i2c_wait();
        line_rel(PIN_SCL); i2c_wait();
    }
    line_low(PIN_SDA); i2c_wait();
    line_rel(PIN_SCL); i2c_wait();
    line_rel(PIN_SDA); i2c_wait();
}

static void i2c_start(void) {
    line_rel(PIN_SDA); line_rel(PIN_SCL); i2c_wait();
    line_low(PIN_SDA); i2c_wait();
    line_low(PIN_SCL); i2c_wait();
}

static void i2c_stop(void) {
    line_low(PIN_SDA); i2c_wait();
    line_rel(PIN_SCL); i2c_wait();
    line_rel(PIN_SDA); i2c_wait();
}

static bool i2c_write_byte(uint8_t b) {        // true = ACK
    for (int i = 7; i >= 0; i--) {
        if (b & (1u << i)) line_rel(PIN_SDA); else line_low(PIN_SDA);
        i2c_wait();
        line_rel(PIN_SCL); i2c_wait();
        line_low(PIN_SCL);
    }
    line_rel(PIN_SDA); i2c_wait();
    line_rel(PIN_SCL); i2c_wait();
    bool ack = !gpio_get(PIN_SDA);
    line_low(PIN_SCL); i2c_wait();
    return ack;
}

static uint8_t i2c_read_byte(bool ack) {
    uint8_t b = 0;
    line_rel(PIN_SDA);
    for (int i = 0; i < 8; i++) {
        i2c_wait();
        line_rel(PIN_SCL); i2c_wait();
        b = (uint8_t)((b << 1) | gpio_get(PIN_SDA));
        line_low(PIN_SCL);
    }
    if (ack) line_low(PIN_SDA);
    i2c_wait();
    line_rel(PIN_SCL); i2c_wait();
    line_low(PIN_SCL); i2c_wait();
    line_rel(PIN_SDA);
    return b;
}

static bool reg_read(uint8_t reg, uint8_t *val) {
    i2c_start();
    bool ok = i2c_write_byte(ZUFALL_ADDR << 1) && i2c_write_byte(reg);
    if (ok) {
        i2c_start();                                 // repeated START
        ok = i2c_write_byte((ZUFALL_ADDR << 1) | 1);
        if (ok) *val = i2c_read_byte(false);
    }
    i2c_stop();
    return ok;
}

static bool reg_write(uint8_t reg, uint8_t val) {
    i2c_start();
    bool ok = i2c_write_byte(ZUFALL_ADDR << 1) && i2c_write_byte(reg) && i2c_write_byte(val);
    i2c_stop();
    return ok;
}

// ---------------------------------------------------------------- bit rate

static volatile uint32_t strobe_edges;

static void strobe_irq(uint gpio, uint32_t events) {
    (void)events;
    if (gpio == PIN_STROBE) strobe_edges++;
}

// STROBE edges per second = bits per second (STROBE changes once per bit).
static uint32_t measure_rate(void) {
    strobe_edges = 0;
    gpio_set_irq_enabled_with_callback(PIN_STROBE, GPIO_IRQ_EDGE_RISE | GPIO_IRQ_EDGE_FALL,
                                       true, strobe_irq);
    sleep_ms(1000);
    gpio_set_irq_enabled(PIN_STROBE, GPIO_IRQ_EDGE_RISE | GPIO_IRQ_EDGE_FALL, false);
    return strobe_edges;
}

// ---------------------------------------------------------------- commands

static void cmd_info(void) {
    static const uint8_t regs[4] = { 0, 1, 2, 4 };
    uint8_t v[4];
    bool i2c_ok = true;
    for (int i = 0; i < 4 && i2c_ok; i++) i2c_ok = reg_read(regs[i], &v[i]);
    int fault = gpio_get(PIN_FAULT);
    uint32_t rate = measure_rate();
    if (i2c_ok)
        printf("OK ID=0x%02x VERSION=0x%02x STATUS=0x%02x CONFIG=0x%02x ",
               v[0], v[1], v[2], v[3]);
    else
        printf("OK I2C=noack ");
    printf("FAULT=%d RATE=%lu RO2_MHZ=%.2f\n", fault, (unsigned long)rate,
           rate * 4096.0 / 1e6);
    fflush(stdout);
}

// One restart: reconfigure the FPGA, wait for FAULT high (configuring or in
// startup) and then low (startup tests passed), capture the first N bits.
static void restart_one(uint32_t bits) {
    // While CRESET is low and during configuration the FPGA releases its
    // pins, so FAULT reads high (pull-ups); after startup it goes low. If
    // FAULT never goes high, CRESET is not connected: report a timeout.
    gpio_put(PIN_CRESET, 0);
    gpio_set_dir(PIN_CRESET, GPIO_OUT);
    sleep_ms(2);
    bool seen_high = gpio_get(PIN_FAULT);
    gpio_set_dir(PIN_CRESET, GPIO_IN);
    absolute_time_t t0 = get_absolute_time();
    bool ok = false;
    while (seen_high && absolute_time_diff_us(t0, get_absolute_time()) < 3000000) {
        if (!gpio_get(PIN_FAULT)) {
            ok = true;
            break;
        }
    }
    if (!ok) {
        n_faults = 0; n_overflow = 0;
        send_end(0, true);
        return;
    }
    sm_start();                      // STROBE is low after configuration
    bool to;
    uint32_t got = capture_stream(bits, &to);
    send_end(got, to);
}

static bool parse_u32(const char *s, uint32_t *v) {
    if (!s) return false;
    char *e;
    unsigned long x = strtoul(s, &e, 0);
    if (e == s) return false;
    *v = (uint32_t)x;
    return true;
}

static void handle(char *line) {
    char *cmd = strtok(line, " \t");
    char *a1 = strtok(NULL, " \t");
    char *a2 = strtok(NULL, " \t");
    uint32_t x, y;
    if (!cmd) return;

    if (!strcmp(cmd, "info")) {
        cmd_info();
    } else if (!strcmp(cmd, "read") && parse_u32(a1, &x)) {
        uint8_t v;
        if (reg_read((uint8_t)x, &v)) printf("OK 0x%02x\n", v);
        else printf("ERR noack\n");
    } else if (!strcmp(cmd, "write") && parse_u32(a1, &x) && parse_u32(a2, &y)) {
        printf(reg_write((uint8_t)x, (uint8_t)y) ? "OK\n" : "ERR noack\n");
    } else if (!strcmp(cmd, "clear")) {
        printf(reg_write(3, 0x01) ? "OK\n" : "ERR noack\n");
    } else if (!strcmp(cmd, "cap") && parse_u32(a1, &x) && x > 0) {
        gpio_put(PIN_LED_G, 0);
        sm_start();
        bool to;
        uint32_t got = capture_stream(x, &to);
        send_end(got, to);
        gpio_put(PIN_LED_G, 1);
    } else if (!strcmp(cmd, "restart") && parse_u32(a1, &x) && parse_u32(a2, &y) && y > 0) {
        gpio_put(PIN_LED_G, 0);
        for (uint32_t k = 0; k < x; k++) restart_one(y);
        gpio_put(PIN_LED_G, 1);
    } else if (!strcmp(cmd, "recover")) {
        i2c_recover();
        printf("OK\n");
    } else if (!strcmp(cmd, "version")) {
        printf("OK zufall-werkzeug 1\n");
    } else {
        printf("ERR usage: info | read R | write R V | clear | cap N | restart K N | recover\n");
    }
    fflush(stdout);
}

int main(void) {
    stdio_init_all();

    gpio_init(PIN_LED_G); gpio_set_dir(PIN_LED_G, GPIO_OUT); gpio_put(PIN_LED_G, 1);
    gpio_init(PIN_LED_R); gpio_set_dir(PIN_LED_R, GPIO_OUT); gpio_put(PIN_LED_R, 1);

    gpio_init(PIN_FAULT);
    gpio_set_dir(PIN_FAULT, GPIO_IN);
    gpio_pull_up(PIN_FAULT);

    gpio_init(PIN_CRESET);           // open drain, released (Winzig pull-up)
    gpio_put(PIN_CRESET, 0);
    gpio_set_dir(PIN_CRESET, GPIO_IN);
    gpio_disable_pulls(PIN_CRESET);

    i2c_init_pins();
    i2c_recover();
    sm_init();
    multicore_launch_core1(core1_main);

    char line[64];
    size_t n = 0;
    for (;;) {
        gpio_put(PIN_LED_R, !gpio_get(PIN_FAULT));   // red LED = FAULT
        int c = getchar_timeout_us(1000);
        if (c == PICO_ERROR_TIMEOUT) continue;
        if (c == '\r' || c == '\n') {
            line[n] = 0;
            if (n) handle(line);
            n = 0;
        } else if (n < sizeof line - 1) {
            line[n++] = (char)c;
        }
    }
}
