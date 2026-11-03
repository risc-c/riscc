#ifndef RISCC_LIBM_SHIFT_H
#define RISCC_LIBM_SHIFT_H

/* Expose short limb loops to the optimizer while retaining shared external
 * fallbacks. Nano uses its branch-based assembly shifts: it has no funnels. */
#include "internal.h"

#if !defined(__RISCC_NANO__)
#ifndef RISCC_MATH_SHIFT_LINKAGE
#define RISCC_MATH_SHIFT_LINKAGE extern inline __attribute__((gnu_inline))
#endif

#define RISCC_INLINE_LIMB_BITS (8u * sizeof(unsigned int))

RISCC_MATH_SHIFT_LINKAGE void __riscc_math_shift_left_one(
    riscc_math_uint *value, unsigned int words)
{
    unsigned int previous = 0;
    unsigned int i;
    for (i = 0; i != words; ++i)
    {
        unsigned int current = value->limb[i];
        value->limb[i] = (current << 1) |
            (previous >> (RISCC_INLINE_LIMB_BITS - 1));
        previous = current;
    }
}

RISCC_MATH_SHIFT_LINKAGE void __riscc_math_shift_left_two(
    riscc_math_uint *value, unsigned int words)
{
    unsigned int previous = 0;
    unsigned int i;
    for (i = 0; i != words; ++i)
    {
        unsigned int current = value->limb[i];
        value->limb[i] = (current << 2) |
            (previous >> (RISCC_INLINE_LIMB_BITS - 2));
        previous = current;
    }
}

RISCC_MATH_SHIFT_LINKAGE void __riscc_math_shift_right_one(
    riscc_math_uint *value, unsigned int words)
{
    unsigned int previous = 0;
    while (words)
    {
        unsigned int current;
        --words;
        current = value->limb[words];
        value->limb[words] = (current >> 1) |
            (previous << (RISCC_INLINE_LIMB_BITS - 1));
        previous = current;
    }
}

#undef RISCC_INLINE_LIMB_BITS
#undef RISCC_MATH_SHIFT_LINKAGE
#endif

#endif
