#include <riscc/os.h>
#include "libc/test.h"

int main(void)
{
    riscc_timer_t timer;
    riscc_os_start();
    riscc_timer_start(&timer, 0, 3);
    CHECK(!riscc_timer_poll(&timer), 1);

    /* Start just after an ISS tick. Backdate the sample across 16-bit wrap
     * without spending 65,536 ticks in the simulator. */
    uint16_t start = riscc_ticks();
    while (riscc_ticks() == start)
        ;
    start = riscc_ticks();
    riscc_timer_start(&timer, 10, 0);
    timer.since = start - 9;
    CHECK(timer.since > start, 2);
    CHECK(!riscc_timer_poll(&timer), 3);
    riscc_sleep(1);
    CHECK(riscc_timer_poll(&timer), 4);
    CHECK(!riscc_timer_poll(&timer), 5);

    /* Deadlines at 3, 8, 13, 18. At 16 only one event is delivered, and
     * the next one remains due in two ticks rather than a full period. */
    riscc_timer_start(&timer, 3, 5);
    timer.since -= 16;
    CHECK(riscc_timer_poll(&timer) && !riscc_timer_poll(&timer), 6);
    riscc_sleep(1);
    CHECK(!riscc_timer_poll(&timer), 7);
    riscc_sleep(1);
    CHECK(riscc_timer_poll(&timer), 8);
    riscc_timer_start(&timer, UINT16_MAX, 0);
    CHECK(!riscc_timer_poll(&timer), 9);
    pass();
}
