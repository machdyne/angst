/* Copyright (c) 2026 Lone Dynamics Corporation. All rights reserved.
 * Angst is released under the LDOL; see LICENSE.md.
 *
 * Nudel test: compiler-generated code (calls, recursion, stack, bytes and
 * halfwords, shifts, compares, switch tables). Results go to the
 * signature; known answers are checked.
 */
#include <stdint.h>

#define FAIL (*(volatile uint32_t *)0xFFFFFFF8)
#define CHECK(c) do { if (!(c)) FAIL = 1; } while (0)

void *memcpy(void *d, const void *s, unsigned n)     /* no C library */
{
    uint8_t *dp = d;
    const uint8_t *sp = s;
    while (n--) *dp++ = *sp++;
    return d;
}

uint32_t begin_signature[64];
uint32_t end_signature[1];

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

static int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }

static uint32_t mul(uint32_t a, uint32_t b)       /* no M extension */
{
    uint32_t r = 0;
    while (b) { if (b & 1) r += a; a <<= 1; b >>= 1; }
    return r;
}

static void sort(int16_t *v, int n)
{
    for (int i = 1; i < n; i++) {
        int16_t x = v[i];
        int j = i - 1;
        while (j >= 0 && v[j] > x) { v[j + 1] = v[j]; j--; }
        v[j + 1] = x;
    }
}

static int classify(int x)
{
    switch (x) {
    case 0: return 10; case 1: return 11; case 2: return 13; case 3: return 17;
    case 4: return 19; case 5: return 23; case 6: return 29; default: return -1;
    }
}

int main(void)
{
    static const char msg[] = "123456789";
    int16_t v[8] = { 300, -5, 7, -32768, 32767, 0, -1, 42 };
    uint32_t *s = begin_signature;

    *s++ = crc32((const uint8_t *)msg, 9);
    CHECK(begin_signature[0] == 0xCBF43926);
    *s++ = fib(15);
    CHECK(begin_signature[1] == 610);
    *s++ = mul(123457, 98765);
    CHECK(begin_signature[2] == 123457u * 98765u);
    sort(v, 8);
    for (int i = 0; i < 8; i++) *s++ = (uint32_t)(int32_t)v[i];
    CHECK(v[0] == -32768 && v[7] == 32767 && v[3] == 0);
    for (int i = -1; i < 9; i++) *s++ = classify(i);
    volatile int32_t a = -12345678;
    volatile uint32_t b = 0x80000001;
    *s++ = a >> 7;  *s++ = (uint32_t)a >> 7;  *s++ = b << 31;
    *s++ = a < (int32_t)b;  *s++ = (uint32_t)a < b;
    CHECK((a >> 7) == -96451);
    return 0;
}
