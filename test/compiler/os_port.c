/* Synthetic BSP: no peripherals. Only the test result goes to the fixture. */
#include <time.h>
#include "os/internal.h"
#include "result.h"

static volatile uint16_t ticks;
static riscc_thread_t *slot;
static volatile unsigned signaled, resumed;
static riscc_thread_t worker;
static uintptr_t stack[64];

clock_t clock(void)
{
    return ticks;
}

void riscc_os_port_start(void)
{
    ticks = UINT16_MAX - 3;
}

riscc_thread_t *riscc_os_port_poll(void)
{
    ++ticks;
    if (!signaled)
        return NULL;
    riscc_thread_t *ready = slot;
    slot = NULL;
    return ready;
}

static void wait_for_event(void *arg)
{
    (void)arg;
    lock();
    riscc_os_block(&slot);
    resumed = 1;
}

int main(void)
{
    if (riscc_thread_create(&worker, wait_for_event, NULL, stack, 64))
        RESULT_WORD = 0xc001;
    riscc_os_start();
    if (clock() != UINT16_MAX - 3)
        RESULT_WORD = 0xc002;
    riscc_yield();
    if (slot != &worker || resumed)
        RESULT_WORD = 0xc003;

    /* Skipping the blocked worker must not poll the BSP a second time. */
    uint16_t before = ticks;
    riscc_yield();
    if ((uint16_t)(ticks - before) != 1 || resumed)
        RESULT_WORD = 0xc006;

    /* No runnable peer: both sleep and software timers must use BSP time. */
    riscc_timer_t timer;
    riscc_timer_start(&timer, 5, 0);
    riscc_sleep(5);
    if (!riscc_timer_poll(&timer) || resumed)
        RESULT_WORD = 0xc004;
    signaled = 1;
    riscc_yield();
    RESULT_WORD = resumed && !slot ? 0x600d : 0xc005;
    return 0;
}
