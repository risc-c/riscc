#include "bench.h"

static volatile unsigned seed = 0xace1u;

int main(void)
{
    unsigned x = seed;
    for (unsigned i = 0; i != 1024; ++i)
    {
        x += 0x9e37u;
        x ^= x >> 5;
        x += x << 3;
        x ^= x << 7;
    }

#if __RISCC_XLEN__ == 32
    bench_finish(x != 0xdbe20932u, 0);
#else
    bench_finish(x != 0xa2b6u, 0);
#endif
}
