#include "internal.h"

void riscc_timer_start(riscc_timer_t *timer, uint16_t delay, uint16_t period)
{
    timer->since = (uint16_t)clock();
    timer->delay = delay;
    timer->period = period;
}

int riscc_timer_poll(riscc_timer_t *timer)
{
    uint16_t elapsed = elapsed_ticks(&timer->since);
    if (!timer->delay)
        return 0;
    if (elapsed < timer->delay)
    {
        timer->delay -= elapsed;
        return 0;
    }
    /* Preserve phase even if a thread was suspended across multiple ticks. */
    timer->delay = timer->period ? timer->period - (elapsed - timer->delay) % timer->period : 0;
    return 1;
}
