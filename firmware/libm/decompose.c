#include <math.h>
#include <stdint.h>

#include "internal.h"

static void shift_float_left(riscc_float_shape *shape)
{
    shape->bits <<= 1;
}

static void shift_double_left(riscc_double_shape *shape)
{
    shape->bits <<= 1;
}

float modff(float value, float *integral)
{
    riscc_float_shape shape = {value};
    unsigned int exponent = (shape.word[1] >> 7) & 0xff;

    *integral = truncf(value);
    if (exponent == 0xff)
    {
        if ((shape.word[1] & UINT16_C(0x007f)) || shape.word[0])
            return value;
        shape.word[0] = 0;
        shape.word[1] &= UINT16_C(0x8000);
        return shape.value;
    }
    return copysignf(value - *integral, value);
}

double modf(double value, double *integral)
{
    riscc_double_shape shape = {value};
    unsigned int exponent = (shape.word[3] >> 4) & 0x7ff;

    *integral = trunc(value);
    if (exponent == 0x7ff)
    {
        if ((shape.word[3] & UINT16_C(0x000f)) || shape.word[2] ||
            shape.word[1] || shape.word[0])
            return value;
        shape.word[0] = 0;
        shape.word[1] = 0;
        shape.word[2] = 0;
        shape.word[3] &= UINT16_C(0x8000);
        return shape.value;
    }
    return copysign(value - *integral, value);
}

long double modfl(long double value, long double *integral)
{
    double integer;
    double fraction = modf((double)value, &integer);
    *integral = (long double)integer;
    return (long double)fraction;
}

float frexpf(float value, int *result_exponent)
{
    riscc_float_shape shape = {value};
    uint16_t sign = shape.word[1] & UINT16_C(0x8000);
    unsigned int exponent = (shape.word[1] >> 7) & 0xff;
    int unbiased;

    *result_exponent = 0;
    if (exponent == 0xff || !(shape.word[0] || (shape.word[1] & 0x7fff)))
        return value;
    shape.word[1] &= UINT16_C(0x7fff);
    if (exponent)
        unbiased = (int)exponent - 127;
    else
    {
        unbiased = -126;
        while (!(shape.word[1] & UINT16_C(0x0080)))
        {
            shift_float_left(&shape);
            --unbiased;
        }
    }
    *result_exponent = unbiased + 1;
    shape.word[1] =
        sign | UINT16_C(0x3f00) | (shape.word[1] & UINT16_C(0x007f));
    return shape.value;
}

double frexp(double value, int *result_exponent)
{
    riscc_double_shape shape = {value};
    uint16_t sign = shape.word[3] & UINT16_C(0x8000);
    unsigned int exponent = (shape.word[3] >> 4) & 0x7ff;
    int unbiased;

    *result_exponent = 0;
    if (exponent == 0x7ff ||
        !(shape.word[0] || shape.word[1] || shape.word[2] ||
            (shape.word[3] & 0x7fff)))
        return value;
    shape.word[3] &= UINT16_C(0x7fff);
    if (exponent)
        unbiased = (int)exponent - 1023;
    else
    {
        unbiased = -1022;
        while (!(shape.word[3] & UINT16_C(0x0010)))
        {
            shift_double_left(&shape);
            --unbiased;
        }
    }
    *result_exponent = unbiased + 1;
    shape.word[3] =
        sign | UINT16_C(0x3fe0) | (shape.word[3] & UINT16_C(0x000f));
    return shape.value;
}

long double frexpl(long double value, int *result_exponent)
{
    return (long double)frexp((double)value, result_exponent);
}

/* Work in units of the least subnormal until the hidden bit appears.
 * Check overflow before adding n (which may be INT_MAX). For underflow,
 * keep the last discarded bit separate from sticky and round just once;
 * a carry into the hidden bit naturally gives the smallest normal.
 * Keep the scaling body out of the long-exponent and long-double wrappers. */
#define DEFINE_SCALE(name, real, shape, type, shift, max_exp)             \
__attribute__((noinline)) real name(real value, int n)                    \
{                                                                         \
    const type hidden = (type)1 << shift;                                 \
    const type infinity = (type)max_exp << shift;                         \
    shape result = {value};                                               \
    type x = result.bits & (infinity | (hidden - 1));                     \
    type sign = result.bits ^ x;                                          \
    int field = x >> shift;                                               \
    if (field == max_exp)                                                 \
    {                                                                     \
        if (x != infinity)                                                \
            result.bits |= hidden >> 1;                                   \
        return result.value;                                              \
    }                                                                     \
    if (!field)                                                           \
    {                                                                     \
        if (!x)                                                           \
            return value;                                                 \
        while (n > 0 && x < hidden)                                       \
        {                                                                 \
            x <<= 1;                                                      \
            --n;                                                          \
        }                                                                 \
        field = 1;                                                        \
    }                                                                     \
    else                                                                  \
        x = (x & (hidden - 1)) | hidden;                                  \
                                                                          \
    if (n >= max_exp - field)                                             \
        x = infinity;                                                     \
    else if ((n += field) > 0)                                            \
        x += (type)(n - 1) << shift;                                      \
    else if (n < -shift)                                                  \
        x = 0;                                                            \
    else                                                                  \
    {                                                                     \
        unsigned int sticky = 0;                                          \
        while (n < 0)                                                     \
        {                                                                 \
            sticky |= (unsigned int)x;                                    \
            x >>= 1;                                                      \
            ++n;                                                          \
        }                                                                 \
        unsigned int guard = (unsigned int)x & 1;                         \
        x >>= 1;                                                          \
        x += guard & (sticky | (unsigned int)x);                          \
    }                                                                     \
    result.bits = sign | x;                                               \
    return result.value;                                                  \
}

DEFINE_SCALE(scalbnf, float, riscc_float_shape, uint32_t, 23, 255)
DEFINE_SCALE(scalbn, double, riscc_double_shape, uint64_t, 52, 2047)

long double scalbnl(long double value, int exponent)
{
    return (long double)scalbn((double)value, exponent);
}

float ldexpf(float, int) __attribute__((alias("scalbnf")));
double ldexp(double, int) __attribute__((alias("scalbn")));

long double ldexpl(long double, int) __attribute__((alias("scalbnl")));

float scalblnf(float value, long exponent)
{
    if (exponent > INT16_MAX)
        exponent = INT16_MAX;
    else if (exponent < INT16_MIN)
        exponent = INT16_MIN;
    return scalbnf(value, (int)exponent);
}

double scalbln(double value, long exponent)
{
    if (exponent > INT16_MAX)
        exponent = INT16_MAX;
    else if (exponent < INT16_MIN)
        exponent = INT16_MIN;
    return scalbn(value, (int)exponent);
}

long double scalblnl(long double value, long exponent)
{
    return (long double)scalbln((double)value, exponent);
}

int ilogbf(float value)
{
    riscc_float_shape shape = {value};
    unsigned int exponent = (shape.word[1] >> 7) & 0xff;
    int result;

    if (!(shape.word[0] || (shape.word[1] & UINT16_C(0x7fff))))
        return FP_ILOGB0;
    if (exponent == 0xff)
        return FP_ILOGBNAN;
    if (exponent)
        return (int)exponent - 127;
    result = -127;
    while (!(shape.word[1] & UINT16_C(0x0040)))
    {
        shift_float_left(&shape);
        --result;
    }
    return result;
}

int ilogb(double value)
{
    riscc_double_shape shape = {value};
    unsigned int exponent = (shape.word[3] >> 4) & 0x7ff;
    int result;

    if (!(shape.word[0] || shape.word[1] || shape.word[2] ||
            (shape.word[3] & UINT16_C(0x7fff))))
        return FP_ILOGB0;
    if (exponent == 0x7ff)
        return FP_ILOGBNAN;
    if (exponent)
        return (int)exponent - 1023;
    result = -1023;
    while (!(shape.word[3] & UINT16_C(0x0008)))
    {
        shift_double_left(&shape);
        --result;
    }
    return result;
}

int ilogbl(long double value)
{
    return ilogb((double)value);
}

float logbf(float value)
{
    riscc_float_shape shape = {value};
    unsigned int exponent = (shape.word[1] >> 7) & 0xff;

    if (!(shape.word[0] || (shape.word[1] & UINT16_C(0x7fff))))
    {
        shape.bits = UINT32_C(0xff800000);
        return shape.value;
    }
    if (exponent == 0xff)
    {
        shape.word[1] &= UINT16_C(0x7fff);
        if ((shape.word[1] & UINT16_C(0x007f)) || shape.word[0])
            shape.word[1] |= UINT16_C(0x0040);
        return shape.value;
    }
    return (float)ilogbf(value);
}

double logb(double value)
{
    riscc_double_shape shape = {value};
    unsigned int exponent = (shape.word[3] >> 4) & 0x7ff;

    if (!(shape.word[0] || shape.word[1] || shape.word[2] ||
            (shape.word[3] & UINT16_C(0x7fff))))
    {
        shape.bits = UINT64_C(0xfff0000000000000);
        return shape.value;
    }
    if (exponent == 0x7ff)
    {
        shape.word[3] &= UINT16_C(0x7fff);
        if ((shape.word[3] & UINT16_C(0x000f)) || shape.word[2] ||
            shape.word[1] || shape.word[0])
            shape.word[3] |= UINT16_C(0x0008);
        return shape.value;
    }
    return (double)ilogb(value);
}

long double logbl(long double value)
{
    return (long double)logb((double)value);
}
