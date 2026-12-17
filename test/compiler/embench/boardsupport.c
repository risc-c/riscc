/* Simulation port; the upstream main and timed workloads remain unchanged. */
#include <stdint.h>
#include <stdio.h>
#include "support.h"

#if GLOBAL_SCALE_FACTOR < 1 || GLOBAL_SCALE_FACTOR > 0xffffffffu
#error "EMBENCH_SCALE must be a positive 32-bit integer"
#endif
#if WARMUP_HEAT < 0 || WARMUP_HEAT > 0x7fffffff
#error "EMBENCH_WARMUP must be a nonnegative int"
#endif

static uint64_t start_ticks, stop_ticks;

/* Reading low snapshots both halves in the existing benchmark RTL fixture. */
static uint64_t read_cycles(void)
{
    uint32_t low = *(volatile uint32_t *)0xffffffd0u;
    uint32_t high = *(volatile uint32_t *)0xffffffd4u;
    return ((uint64_t)high << 32) | low;
}

void initialise_board(void) {}

void start_trigger(void)
{
    __asm__ volatile ("" ::: "memory");
    start_ticks = read_cycles();
    __asm__ volatile ("" ::: "memory");
}

void stop_trigger(void)
{
    __asm__ volatile ("" ::: "memory");
    stop_ticks = read_cycles();
    __asm__ volatile ("" ::: "memory");
}

int putchar(int character)
{
    *(volatile uint32_t *)0xffffffe0u = (unsigned char)character;
    return (unsigned char)character;
}

int getchar(void) { return EOF; }

static void finish(int status) __attribute__((noreturn));
static void finish(int status)
{
    uint64_t ticks = stop_ticks - start_ticks;
    printf("RISCC_EMBENCH ticks_hi=%lu ticks_lo=%lu scale=%u warmup=%u status=%u\n",
           (unsigned long)(ticks >> 32), (unsigned long)ticks,
           (unsigned)GLOBAL_SCALE_FACTOR, (unsigned)WARMUP_HEAT,
           (unsigned)status);
    *(volatile uint32_t *)0xfffffffcu = status ? 0xbad0u : 0x600du;
    for (;;)
        ;
}

/* Upstream assert_beebs calls exit on failure. Terminate both simulators
 * immediately with a failing result instead of waiting for their limits. */
void exit(int status) { finish(status ? status : 1); }
void abort(void) { finish(1); }

extern int embench_main(int argc, char **argv);

int main(void)
{
    finish(embench_main(0, (char **)0));
}
