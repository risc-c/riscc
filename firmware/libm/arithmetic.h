#ifndef RISCC_LIBM_ARITHMETIC_H
#define RISCC_LIBM_ARITHMETIC_H

#include "internal.h"

/* Let the compiler specialize known limb counts and combine comparisons with
 * their callers. Ordinary inlining retains the shared fallbacks when smaller. */
#ifndef RISCC_MATH_ARITHMETIC_LINKAGE
#define RISCC_MATH_ARITHMETIC_LINKAGE extern inline __attribute__((gnu_inline))
#endif

RISCC_MATH_ARITHMETIC_LINKAGE int __riscc_math_compare(
    const riscc_math_uint *left, const riscc_math_uint *right, unsigned int words)
{
    while (words)
    {
        --words;
        if (left->limb[words] != right->limb[words])
            return left->limb[words] < right->limb[words] ? -1 : 1;
    }
    return 0;
}

RISCC_MATH_ARITHMETIC_LINKAGE int __riscc_math_is_zero(
    const riscc_math_uint *value, unsigned int words)
{
    unsigned int i;
    for (i = 0; i != words; ++i)
        if (value->limb[i])
            return 0;
    return 1;
}

RISCC_MATH_ARITHMETIC_LINKAGE void __riscc_math_increment(
    riscc_math_uint *value, unsigned int words)
{
    unsigned int i;
    for (i = 0; i != words; ++i)
    {
        ++value->limb[i];
        if (value->limb[i])
            return;
    }
}

RISCC_MATH_ARITHMETIC_LINKAGE void __riscc_math_subtract(riscc_math_uint *left,
    const riscc_math_uint *right, unsigned int words)
{
    unsigned int borrow = 0;
    unsigned int i;
    for (i = 0; i != words; ++i)
    {
        unsigned int old = left->limb[i];
        unsigned int subtrahend = right->limb[i] + borrow;
        unsigned int wrapped = subtrahend < right->limb[i];
        left->limb[i] = old - subtrahend;
        borrow = wrapped | (old < subtrahend);
    }
}

#undef RISCC_MATH_ARITHMETIC_LINKAGE

#endif
