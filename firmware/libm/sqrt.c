#include <math.h>
#include <stdint.h>

#include "internal.h"

/* Start with the known leading one. After each digit,
 * remainder = (significand * hidden - root^2) / bit. Halving bit doubles
 * the remainder; setting it costs 2*root + bit. Even the doubled remainder
 * is below 16*hidden, so signed subtraction is safe in both formats.
 * At bit == 1 the midpoint squared adds root + 1/4: round up iff the
 * integer remainder exceeds root. An exact square can stop early.
 *
 * For a single-register root, store twice the root so trial needs no
 * shift. Then trial + bit sets the new doubled digit. For multiword
 * roots, setting the digit with OR avoids a carry chain. Scale both
 * sides of the rounding comparison and the increment alike.
 *
 * Keep the arithmetic at the format's own width. After normalization,
 * scale = unbiased exponent + 2*(bias - 1). Halving it gives the biased
 * result exponent minus one, since root supplies the implicit one. */
#define DEFINE_SCALED_ROOT(name, type, shift, bias)                        \
static type name(type significand, unsigned int exponent)                  \
{                                                                          \
    const type hidden = (type)1 << shift;                                  \
    unsigned int scale = exponent + bias - 2;                              \
    if (exponent)                                                          \
        significand |= hidden;                                             \
    else                                                                   \
    {                                                                      \
        ++scale;                                                           \
        while (significand < hidden)                                       \
        {                                                                  \
            significand <<= 1;                                             \
            --scale;                                                       \
        }                                                                  \
    }                                                                      \
    const int doubled = sizeof(type) == sizeof(int);                       \
    type root = hidden << doubled;                                         \
    if (scale & 1)                                                         \
        significand <<= 1;                                                 \
    else if (significand == hidden)                                        \
        goto exact;                                                        \
                                                                           \
    type remainder = significand - hidden;                                 \
    for (type bit = hidden >> 1; bit; bit >>= 1)                           \
    {                                                                      \
        type trial = (doubled ? root : root << 1) | bit;                   \
        remainder <<= 1;                                                   \
        type difference = remainder - trial;                               \
        if (difference >= 0)                                               \
        {                                                                  \
            root = doubled ? trial + bit : root | bit;                     \
            remainder = difference;                                        \
            if (!remainder)                                                \
                goto exact;                                                \
        }                                                                  \
    }                                                                      \
    root += ((remainder << doubled) > root) << doubled;                    \
exact:                                                                     \
    return ((type)(scale >> 1) << shift) + (root >> doubled);              \
}

DEFINE_SCALED_ROOT(scaled_root32, int32_t, 23, 127)
DEFINE_SCALED_ROOT(scaled_root64, int64_t, 52, 1023)

float sqrtf(float value)
{
    riscc_float_shape shape = {value};
    int16_t high = (int16_t)shape.word[1];
    uint32_t fraction = shape.bits & UINT32_C(0x007fffff);
    unsigned int exponent = (shape.word[1] >> 7) & 0xff;

    if (exponent == 0xff)
    {
        if (fraction)
            shape.word[1] |= UINT16_C(0x0040);
        else if (high < 0)
            shape.bits = UINT32_C(0x7fc00000);
        return shape.value;
    }
    if (!exponent && !fraction)
        return value;
    if (high < 0)
        shape.bits = UINT32_C(0x7fc00000);
    else
        shape.bits = scaled_root32(fraction, exponent);
    return shape.value;
}

/* Keep sqrtl from duplicating the double-precision loop. */
__attribute__((noinline)) double sqrt(double value)
{
    riscc_double_shape shape = {value};
    int16_t high = (int16_t)shape.word[3];
    uint64_t fraction = shape.bits & UINT64_C(0x000fffffffffffff);
    unsigned int exponent = (shape.word[3] >> 4) & 0x7ff;

    if (exponent == 0x7ff)
    {
        if (fraction)
            shape.word[3] |= UINT16_C(0x0008);
        else if (high < 0)
            shape.bits = UINT64_C(0x7ff8000000000000);
        return shape.value;
    }
    if (!exponent && !fraction)
        return value;
    if (high < 0)
        shape.bits = UINT64_C(0x7ff8000000000000);
    else
        shape.bits = scaled_root64(fraction, exponent);
    return shape.value;
}

long double sqrtl(long double value)
{
    return (long double)sqrt((double)value);
}
