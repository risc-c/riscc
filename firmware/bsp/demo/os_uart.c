/* The demo controller has two level sources: timer and UART. */
#include <riscc/platform.h>
#include "os/internal.h"

static riscc_thread_t *uart_waiter;

void riscc_os_port_start(void)
{
    RISCC_UART_WORD(RISCC_UART_CTRL) = 0;
    riscc_timer_set_ticks(1);
    RISCC_MMIO_WORD(RISCC_IRQ_ENABLE) = RISCC_IRQ_TIMER | RISCC_IRQ_UART;
}

riscc_thread_t *riscc_os_port_poll(void)
{
    unsigned pending = RISCC_MMIO_WORD(RISCC_IRQ_PENDING);
    if (pending & RISCC_IRQ_TIMER)
        riscc_timer_set_ticks(1);
    if (!(pending & RISCC_IRQ_UART))
        return NULL;

    /* Leave the byte in the device until the reader consumes it. */
    RISCC_UART_WORD(RISCC_UART_CTRL) = 0;
    riscc_thread_t *ready = uart_waiter;
    uart_waiter = NULL;
    return ready;
}

uint8_t riscc_uart_read(void)
{
    /* RX ready stays asserted until the data read, including when a byte
     * arrives between the status check and the wait. */
    if (!(RISCC_UART_WORD(RISCC_UART_STATUS) & RISCC_UART_RX_READY))
    {
        lock();
        RISCC_UART_WORD(RISCC_UART_CTRL) = RISCC_UART_IRQ_RX;
        riscc_os_block(&uart_waiter);
    }
    return (uint8_t)RISCC_UART_WORD(RISCC_UART_RX);
}
