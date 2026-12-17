#include <string.h>
#include "bench.h"

static _Alignas(unsigned int) unsigned char src[264], dst[264];

int main(void)
{
    static const unsigned int lengths[] = {1, 3, 8, 15, 32, 127, 256};
    unsigned int failed = 0;
    bench_mark(1);
    for (unsigned int i = 0; i < sizeof(lengths) / sizeof(*lengths); ++i)
    {
        unsigned int n = lengths[i];
        for (unsigned int offset = 0; offset < 4; ++offset)
        {
            unsigned char *a = src + offset;
            unsigned char *b = dst + offset;
            memset(a, 'a', n);
            a[n - 1] = 0xfe;
            a[n] = 0;
            memcpy(b, a, n + 1);
            failed |= memchr(a, 0xfe, n) != a + n - 1;
            failed |= memchr(b, 0, n) != 0;
            failed |= memchr(b, *a, n) != b;
            failed |= strlen((char *)b) != n;
            failed |= strcmp((char *)a, (char *)b) != 0;
            memmove(b + 1, b, n + 1);
            failed |= memcmp(a, b + 1, n + 1) != 0;
            memmove(b, b + 1, n + 1);
            failed |= memcmp(a, b, n + 1) != 0;
        }
    }
    bench_mark(0);
    bench_finish(failed, 0);
}
