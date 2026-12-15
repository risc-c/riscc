static volatile unsigned input = 1;

__attribute__((noinline)) static unsigned twice(unsigned x)
{
    return x + x + input;
}

int main(void)
{
    unsigned x = twice(input);
    x = twice(x);
    x = twice(x);
    *(volatile unsigned short *)0xfffe = x == 15 ? 0x600d : 0xbad;
    return 0;
}
