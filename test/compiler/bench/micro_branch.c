#include "bench.h"

static volatile unsigned seed = 0xace1u;

static BENCH_NOINLINE unsigned odd_step(unsigned x)
{
    return (x >> 1) ^ 0xb400u;
}

static BENCH_NOINLINE unsigned even_step(unsigned x, unsigned i)
{
    return x + 0x1357u + i;
}

int main(void)
{
    unsigned x = seed;
    unsigned odd = 0;
    for (unsigned i = 0; i != 1024; ++i)
    {
        if (x & 1u)
        {
            x = odd_step(x);
            ++odd;
        }
        else
            x = even_step(x, i);
    }

#if __RISCC_XLEN__ == 32
    bench_finish(x != 0xc570u || odd != 618, 0);
#else
    bench_finish(x != 0x0730u || odd != 608, 0);
#endif
}
