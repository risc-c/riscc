extern unsigned inner(unsigned, unsigned, unsigned);

unsigned next(unsigned x) { return x + 1; }

// A second full frame in another object must share the same helper pair.
__attribute__((noinline)) unsigned outer(unsigned a, unsigned b, unsigned c)
{
    return inner(a, b, c) + b - a + c;
}

// This private S7 entry must capture its own link before calling the shared
// push. Dynamic indexing keeps the buffer live across the nested S3 calls.
static volatile unsigned seed = 1;

__attribute__((noinline)) static unsigned nested(unsigned a, unsigned b, unsigned c)
{
    volatile unsigned char local[LOCAL_BYTES];
    local[a] = b;
    local[LOCAL_BYTES - 1] = c;
    unsigned x = outer(a, b, c);
    return x + b - a + c + local[a] + local[LOCAL_BYTES - 1];
}

int main(void)
{
    unsigned x = nested(seed, seed + 1, seed + 2);
    *(volatile unsigned short *)0xfffe = x == 21 ? 0x600d : 0xbad;
    return 0;
}
