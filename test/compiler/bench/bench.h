#ifndef RISCC_COMPILER_BENCH_H
#define RISCC_COMPILER_BENCH_H

#include <stdint.h>
#include <riscc/platform.h>

#define BENCH_NOINLINE __attribute__((noinline))
#define BENCH_RESULT RISCC_MMIO_WORD(RISCC_TEST_RESULT)

// Simulation timing markers: iteration count starts the interval; zero ends it.
static inline void bench_mark(uint16_t iterations)
{
    __asm__ volatile ("" ::: "memory");
    RISCC_MMIO_WORD(RISCC_TEST_MARKER) = iterations;
    __asm__ volatile ("" ::: "memory");
}

static __attribute__((noreturn)) void bench_finish(uint16_t actual,
    uint16_t expected)
{
    BENCH_RESULT = actual == expected ? UINT16_C(0x600d) : actual;
    for (;;)
        ;
}

static uint16_t bench_fold32(uint32_t value)
{
    return (uint16_t)(value ^ (value >> 16));
}

#endif
