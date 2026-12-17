#include <math.h>
#include <stdint.h>

#include "internal.h"

/* Use biased exponents minus one: the leading bit supplies the missing
 * unit when packing. Only the divisor needs normalizing. Even a subnormal
 * dividend starts below twice the normalized divisor, and each reduction
 * restores that bound. The difference therefore fits a signed integer of
 * the format's width. A subnormal remainder is exact (both inputs are
 * multiples of the least subnormal), so no rounding bits are needed. */
#define DEFINE_FMOD(name, real, shape, type, shift, max_exp)              \
real name(real numerator, real denominator)                               \
{                                                                         \
    const type hidden = (type)1 << shift;                                 \
    const type infinity = (type)max_exp << shift;                         \
    shape left = {numerator}, right = {denominator};                      \
    type x = left.bits & (infinity | (hidden - 1));                       \
    type y = right.bits & (infinity | (hidden - 1));                      \
    int ex = x >> shift;                                                  \
    int ey = y >> shift;                                                  \
                                                                          \
    if (ex == max_exp && x != infinity)                                   \
    {                                                                     \
        left.bits |= hidden >> 1;                                         \
        return left.value;                                                \
    }                                                                     \
    if (ey == max_exp && y != infinity)                                   \
    {                                                                     \
        right.bits |= hidden >> 1;                                        \
        return right.value;                                               \
    }                                                                     \
    if (ex == max_exp || !y)                                              \
    {                                                                     \
        left.bits = infinity | (hidden >> 1);                             \
        return left.value;                                                \
    }                                                                     \
    if (x < y)                                                            \
        return numerator;                                                 \
                                                                          \
    left.bits ^= x;                                                       \
    if (ex)                                                               \
    {                                                                     \
        x = (x & (hidden - 1)) | hidden;                                  \
        --ex;                                                             \
    }                                                                     \
    if (ey)                                                               \
    {                                                                     \
        y = (y & (hidden - 1)) | hidden;                                  \
        --ey;                                                             \
    }                                                                     \
    else                                                                  \
        while (y < hidden)                                                \
        {                                                                 \
            y <<= 1;                                                      \
            --ey;                                                         \
        }                                                                 \
                                                                          \
    /* Peel the first digit so every loop shift is an unconditional 1. */ \
    type difference = x - y;                                              \
    if (difference >= 0)                                                  \
        x = difference;                                                   \
    while (ex > ey)                                                       \
    {                                                                     \
        if (!x)                                                           \
            return left.value;                                            \
        x <<= 1;                                                          \
        --ex;                                                             \
        difference = x - y;                                               \
        if (difference >= 0)                                              \
            x = difference;                                               \
    }                                                                     \
    if (!x)                                                               \
        return left.value;                                                \
    while (ex > 0 && x < hidden)                                          \
    {                                                                     \
        x <<= 1;                                                          \
        --ex;                                                             \
    }                                                                     \
    while (ex < 0)                                                        \
    {                                                                     \
        x >>= 1;                                                          \
        ++ex;                                                             \
    }                                                                     \
    left.bits |= ((type)ex << shift) + x;                                 \
    return left.value;                                                    \
}

DEFINE_FMOD(fmodf, float, riscc_float_shape, int32_t, 23, 255)
DEFINE_FMOD(fmod, double, riscc_double_shape, int64_t, 52, 2047)

long double fmodl(long double numerator, long double denominator)
{
    return (long double)fmod((double)numerator, (double)denominator);
}
