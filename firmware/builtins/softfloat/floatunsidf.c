#define DOUBLE_PRECISION
#include "fp_lib.h"

COMPILER_RT_ABI double __floatunsidf(su_int value)
{
    if (!value)
        return 0.0;
    int exponent = exponentBias + 31 - 1;
    if (value < UINT32_C(0x10000))
    {
        value <<= 16;
        exponent -= 16;
    }
    while (!(value & UINT32_C(0x80000000)))
    {
        value <<= 1;
        --exponent;
    }
    return fromRep(((rep_t)exponent << significandBits) + ((rep_t)value << 21));
}
