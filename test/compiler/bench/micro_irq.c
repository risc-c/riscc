#include "bench.h"
#include <riscc/interrupt.h>

enum { REQUESTS = 64, POLL_LIMIT = 1024 };
static volatile unsigned irq_count;

static void handle_irq(void)
{
    (void)RISCC_MMIO_WORD(RISCC_TEST_IRQ);
    ++irq_count;
}

int main(void)
{
    riscc_irq_set_handler(handle_irq);
    riscc_irq_enable();
    for (unsigned request = 1; request <= REQUESTS; ++request)
    {
        RISCC_MMIO_WORD(RISCC_TEST_IRQ) = 1;
        unsigned left = POLL_LIMIT;
        while (irq_count < request && left != 0)
            --left;
        if (irq_count != request)
        {
            riscc_irq_disable();
            bench_finish(0x100u + request, 0);
        }
    }
    riscc_irq_disable();
    bench_finish(irq_count != REQUESTS, 0);
}
