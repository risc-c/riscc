#include "bench.h"

typedef union
{
    uint32_t bits;
    float value;
} float_bits;

static const volatile struct
{
    uint32_t left, right, sum, product, quotient;
} cases[] =
{
    /* Addition halfway with even/odd retained bits, then just above halfway. */
    {0x3f800000, 0x33800000, 0x3f800000, 0x33800000, 0x4b800000},
    {0x3f800001, 0x33800000, 0x3f800002, 0x33800001, 0x4b800001},
    {0x3f800000, 0x33800001, 0x3f800001, 0x33800001, 0x4b7ffffe},
    /* Multiplication ties in both directions and a carry across limbs. */
    {0x3f800001, 0x3fc00000, 0x40200000, 0x3fc00002, 0x3f2aaaac},
    {0x3f800003, 0x3fc00000, 0x40200002, 0x3fc00004, 0x3f2aaaaf},
    {0x3fffffff, 0x3fffffff, 0x407fffff, 0x407ffffe, 0x3f800000},
    /* Cancellation, gradual underflow and the smallest normal sum. */
    {0x3f800000, 0xbf7fffff, 0x33800000, 0xbf7fffff, 0xbf800001},
    {0x00000003, 0x3f000000, 0x3f000000, 0x00000002, 0x00000006},
    {0x007fffff, 0x00000001, 0x00800000, 0x00000000, 0x4afffffe},
    {0x80000001, 0x7f000001, 0x7f000001, 0xb4800001, 0x80000000},
    {0x80000000, 0x80000000, 0x80000000, 0x00000000, 0x7fc00000},
};

int main(void)
{
    uint16_t failed = 0;
    for (unsigned i = 0; i < sizeof cases / sizeof cases[0]; ++i)
    {
        float_bits a = {.bits = cases[i].left};
        float_bits b = {.bits = cases[i].right};
        float_bits sum = {.value = a.value + b.value};
        float_bits product = {.value = a.value * b.value};
        float_bits quotient = {.value = a.value / b.value};

        failed |= sum.bits != cases[i].sum;
        failed |= product.bits != cases[i].product;
        failed |= quotient.bits != cases[i].quotient;
    }
    bench_finish(failed, 0);
}
