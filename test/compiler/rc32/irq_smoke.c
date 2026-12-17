#include <stdint.h>
#include <riscc/interrupt.h>
#include <riscc/platform.h>

volatile uint32_t irq_count;

void irq_smoke_clobber_s(void);

/* This non-leaf path must use the IRQ-private r7 stack. */
static __attribute__((noinline)) void irq_acknowledge(void)
{
    (void)RISCC_MMIO_WORD(RISCC_TEST_IRQ);
}

void irq_smoke_handler(void)
{
    ++irq_count;
    irq_smoke_clobber_s();
    irq_acknowledge();
}

void irq_smoke_install(void)
{
    riscc_irq_set_handler(irq_smoke_handler);
}
