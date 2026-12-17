#include <riscc/os.h>
#include <riscc/platform.h>
#include "libc/test.h"

static riscc_thread_t reader;
static uintptr_t stack[64];
static volatile unsigned received;

static void read_bytes(void *arg)
{
    (void)arg;
    CHECK(riscc_uart_read() == 'A', 1);
    CHECK(riscc_uart_read() == 'z', 2);
    CHECK(riscc_uart_read() == '!', 3);
    CHECK(!(RISCC_UART_WORD(RISCC_UART_STATUS) & RISCC_UART_RX_READY), 4);
    received = 1;
    /* The empty read must block without preventing further timer ticks. */
    riscc_uart_read();
    fail(5);
}

int main(void)
{
    CHECK(!riscc_thread_create(&reader, read_bytes, NULL, stack, 64), 6);
    riscc_os_start();
    riscc_yield();
    CHECK(received, 7);
    riscc_sleep(2);
    CHECK(reader.waiting != NULL, 8);
    pass();
}
