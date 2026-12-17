#include <riscc/platform.h>
#include "os/internal.h"

/* The archive's default port uses only the timer. Pulling riscc_uart_read
 * from os_uart.o replaces both hooks without a runtime feature check. */
__attribute__((weak)) void riscc_os_port_start(void)
{
    riscc_timer_set_ticks(1);
    RISCC_MMIO_WORD(RISCC_IRQ_ENABLE) = RISCC_IRQ_TIMER;
}

__attribute__((weak)) riscc_thread_t *riscc_os_port_poll(void)
{
    if (RISCC_MMIO_WORD(RISCC_IRQ_PENDING) & RISCC_IRQ_TIMER)
        riscc_timer_set_ticks(1);
    return NULL;
}
