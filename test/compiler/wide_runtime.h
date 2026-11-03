#ifndef RISCC_TEST_WIDE_RUNTIME_H
#define RISCC_TEST_WIDE_RUNTIME_H

/* Products are precomputed modulo 2^64, independently of the target. */
static const volatile struct
{
    u64 left, right, product;
} wide_multiply_cases[] =
{
    {0x0000000000000000ull, 0x0000000000000000ull, 0x0000000000000000ull},
    {0xffffffffffffffffull, 0x0000000000000000ull, 0x0000000000000000ull},
    {0xffffffffffffffffull, 0x0000000000000001ull, 0xffffffffffffffffull},
    {0xffffffffffffffffull, 0x0000000000000003ull, 0xfffffffffffffffdull},
    {0x00000000ffffffffull, 0x0000000000000003ull, 0x00000002fffffffdull},
    {0xffffffff00000000ull, 0x0000000000000003ull, 0xfffffffd00000000ull},
    {0x5555555555555555ull, 0x0000000000000003ull, 0xffffffffffffffffull},
    {0xffffffffffffffffull, 0xffffffffffffffffull, 0x0000000000000001ull},
    {0x8000000000000000ull, 0x0000000000000002ull, 0x0000000000000000ull},
    {0x00000000ffffffffull, 0x00000000ffffffffull, 0xfffffffe00000001ull},
    {0x0000000100000001ull, 0x0000000100000001ull, 0x0000000200000001ull},
    {0xffffffff00000000ull, 0x0000000000000002ull, 0xfffffffe00000000ull},
    {0x123456789abcdef0ull, 0xfedcba9876543210ull, 0x236d88fe5618cf00ull},
    {0x0000000100000000ull, 0x0000000100000000ull, 0x0000000000000000ull},
    {0x0000000100000001ull, 0x8000000000000001ull, 0x8000000100000001ull},
    {0x8000000000000001ull, 0x8000000000000001ull, 0x0000000000000001ull},
    {0xffffffffffffffffull, 0x123456789abcdef0ull, 0xedcba98765432110ull},
    {0x0d03bcf05ec5a5f1ull, 0x846642b6bb331c45ull, 0xdb1b9414436f15f5ull},
    {0x5708a5363bdc5c2cull, 0x1a5adf898725b2b1ull, 0x86f1731f21ce526cull},
    {0x2249adff2dd2ecaaull, 0xd9d0f6346d0b1c22ull, 0x1fae3a43b5340694ull},
    {0xade048f664f6be2dull, 0x0db99459a3132392ull, 0x97b5075f150f9caaull},
    {0x27574bcc041c768dull, 0x04a0191b1d6dab09ull, 0x96bc30569b3959f5ull},
    {0x06fb135770997451ull, 0x0a6240134c9617a4ull, 0xbbb8a9971f37cae4ull},
    {0xb9dc217ad14f018dull, 0xaf41c142c984e4f6ull, 0xa75b36be0101117eull},
    {0x6c373e49bff0acc9ull, 0x849dd3232a924876ull, 0x421eb210ae2a2ca6ull},
    {0xe64d1868a89116bdull, 0x79e1177867faae94ull, 0xdb5ae08250e79b44ull},
};

/* RISC-C is little endian, so limb zero contains the least significant bits. */
typedef union
{
    u64 value;
    u16 limb[4];
} wide_runtime_words;

static __attribute__((noinline)) int check_wide_runtime(void)
{
    static const u64 shift_seeds[] =
    {
        0x8001000200040001ull, 0x7ffe8001a55a5aa5ull,
    };

    for (unsigned i = 0; i < sizeof(wide_multiply_cases) /
                              sizeof(wide_multiply_cases[0]); ++i)
    {
        u64 left = wide_multiply_cases[i].left;
        u64 right = wide_multiply_cases[i].right;
        u64 product = wide_multiply_cases[i].product;
        if ((u64)__muldi3((s64)left, (s64)right) != product ||
            (u64)__muldi3((s64)right, (s64)left) != product)
            return 0;
    }

    for (unsigned i = 0; i < sizeof(shift_seeds) / sizeof(shift_seeds[0]); ++i)
    {
        u64 seed = shift_seeds[i];
        wide_runtime_words left = {.value = seed};
        wide_runtime_words logical = {.value = seed};
        wide_runtime_words arithmetic = {.value = seed};

        for (int count = 0; count < 64; ++count)
        {
            if ((u64)__ashldi3((s64)seed, count) != left.value ||
                __lshrdi3(seed, count) != logical.value ||
                (u64)__ashrdi3((s64)seed, count) != arithmetic.value)
                return 0;

            /* Advance the reference one bit using only 16-bit limbs. */
            for (int limb = 3; limb > 0; --limb)
                left.limb[limb] = (u16)((left.limb[limb] << 1) |
                                        (left.limb[limb - 1] >> 15));
            left.limb[0] = (u16)(left.limb[0] << 1);
            for (int limb = 0; limb < 3; ++limb)
            {
                logical.limb[limb] = (u16)((logical.limb[limb] >> 1) |
                                           ((logical.limb[limb + 1] & 1u) << 15));
                arithmetic.limb[limb] = (u16)((arithmetic.limb[limb] >> 1) |
                                              ((arithmetic.limb[limb + 1] & 1u) << 15));
            }
            logical.limb[3] = (u16)(logical.limb[3] >> 1);
            arithmetic.limb[3] = (u16)((arithmetic.limb[3] >> 1) |
                                       (arithmetic.limb[3] & 0x8000u));
        }
    }
    return 1;
}

#endif
