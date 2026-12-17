#include "bench.h"

#pragma STDC FP_CONTRACT OFF

typedef union
{
    double value;
    uint64_t bits;
} double_bits;

/* Expected binary64 encodings, rounded to nearest, ties to even. */
static const struct
{
    volatile double left, right;
    uint64_t sum, difference, product, quotient;
} cases[] =
{
    /* Ordinary operands, including short significands and all sign pairs. */
    {3.125, 1.375, 0x4012000000000000, 0x3ffc000000000000,
        0x4011300000000000, 0x40022e8ba2e8ba2f},
    {-7.3, 2.1, 0xc014cccccccccccc, 0xc022cccccccccccd,
        0xc02ea8f5c28f5c29, 0xc00bcf3cf3cf3cf3},
    {0.37, -12.9, 0xc0290f5c28f5c290, 0x402a8a3d70a3d70a,
        0xc013178d4fdf3b64, 0xbf9d5edbe1d5edbe},
    {-4.75, -1.2, 0xc017cccccccccccd, 0xc00c666666666666,
        0x4016cccccccccccd, 0x400faaaaaaaaaaab},
    /* Cancellation leaves one spacing above or below 1. */
    {0x1.0000000000001p0, 1.0, 0x4000000000000000, 0x3cb0000000000000,
        0x3ff0000000000001, 0x3ff0000000000001},
    {1.0, -0x1.fffffffffffffp-1, 0x3ca0000000000000, 0x4000000000000000,
        0xbfefffffffffffff, 0xbff0000000000001},
    /* Alignment across limbs, halfway rounding, then complete absorption. */
    {1.25, 0x1.cp-16, 0x3ff4001c00000000, 0x3ff3ffe400000000,
        0x3f01800000000000, 0x40e6db6db6db6db7},
    {-1.125, 0x1.2p-32, 0xbff1ffffffee0000, 0xbff2000000120000,
        0xbdf4400000000000, 0xc1f0000000000000},
    {0x1.0000000000001p0, 0x1p-53, 0x3ff0000000000002, 0x3ff0000000000000,
        0x3ca0000000000001, 0x4340000000000001},
    {0x1p-65, 1.625, 0x3ffa000000000000, 0xbffa000000000000,
        0x3bea000000000000, 0x3bd3b13b13b13b14},
};

int main(void)
{
    uint16_t failed = 0;
#pragma clang loop unroll(disable)
    for (unsigned i = 0; i < sizeof cases / sizeof cases[0]; ++i)
    {
        double a = cases[i].left;
        double b = cases[i].right;
        double_bits sum = {.value = a + b};
        double_bits difference = {.value = a - b};
        double_bits product = {.value = a * b};
        double_bits quotient = {.value = a / b};

        failed |= sum.bits != cases[i].sum;
        failed |= difference.bits != cases[i].difference;
        failed |= product.bits != cases[i].product;
        failed |= quotient.bits != cases[i].quotient;
    }
    bench_finish(failed, 0);
}
