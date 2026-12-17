#include "bench.h"

enum { WORDS = 256, ROUNDS = 16 };
static volatile unsigned words[WORDS];

int main(void)
{
    for (unsigned i = 0; i != WORDS; ++i)
        words[i] = ~i;

    // An odd stride visits every word once per pass through the power-of-two array.
    for (unsigned round = 0; round != ROUNDS; ++round)
    {
        unsigned i = 0;
        do
        {
            words[i] += i + 1;
            i = (i + 17) & (WORDS - 1);
        } while (i != 0);
    }

    for (unsigned i = 0; i != WORDS; ++i)
        if (words[i] != (ROUNDS - 1) * (i + 1))
            bench_finish(i + 1, 0);
    bench_finish(0, 0);
}
