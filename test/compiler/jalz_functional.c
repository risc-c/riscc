// Exercise a real call even when LTO internalizes both functions.
#ifndef __RISCC_JALZ__
#error "expected JALZ code generation"
#endif

#if __RISCC_ABI__ != 1
#error "expected ABI v1"
#endif

static volatile unsigned input = 0x6005;

__attribute__((noinline, section(".text.jalz.test")))
static unsigned zero_page_add(unsigned value)
{
    volatile unsigned saved = value;
    return saved + 7;
}

int main(void)
{
    *(volatile unsigned short *)0xfffe = zero_page_add(input) + 1;
    return 0;
}
