extern unsigned inner(unsigned, unsigned, unsigned);

unsigned next(unsigned x) { return x + 1; }

// A second full frame in another object must share the same helper pair.
__attribute__((noinline)) unsigned outer(unsigned a, unsigned b, unsigned c)
{
    return inner(a, b, c) + b - a + c;
}

int main(void)
{
    unsigned x = outer(1, 2, 3);
    *(volatile unsigned short *)0xfffe = x == 12 ? 0x600d : 0xbad;
    return 0;
}
