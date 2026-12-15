// Force ordered, observable work with several live inputs.
// Compare the unrolled leaf with a loop, including unsigned wraparound.
static volatile unsigned state[4] = { 7, 11, 13, 17 };
static volatile unsigned seed = 23;

#define STEP(p, a, b, c) do {          \
    (p)[0] += (a);                    \
    (p)[1] ^= (p)[0] + (b);           \
    (p)[2] += (p)[1] * (c);           \
    (p)[3] ^= (p)[2] - (a);           \
} while (0)

__attribute__((noinline)) unsigned mix(unsigned a, unsigned b, unsigned c)
{
    volatile unsigned *p = state;
    unsigned initial = p[3];
    STEP(p, a, b, c);
    STEP(p, a, b, c);
    STEP(p, a, b, c);
    STEP(p, a, b, c);
    STEP(p, a, b, c);
    STEP(p, a, b, c);
    return initial + p[3] + a + b + c;
}

int main(void)
{
    unsigned reference[4] = { 7, 11, 13, 17 };
    unsigned a = seed, b = seed + 2, c = seed - 31;
    unsigned result = mix(a, b, c);
    for (unsigned i = 0; i < 6; ++i)
        STEP(reference, a, b, c);
    unsigned ok = result == 17 + reference[3] + a + b + c;
    for (unsigned i = 0; i < 4; ++i)
        ok &= state[i] == reference[i];
    *(volatile unsigned short *)0xfffe = ok ? 0x600d : 0xbad;
    return 0;
}
