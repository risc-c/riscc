#define DOUBLE_PRECISION
#include "fp_lib.h"

COMPILER_RT_ABI double __extendsfdf2(float value)
{
    union
    {
        float f;
        uint32_t bits;
    } in = {value};
    uint32_t x = in.bits & UINT32_C(0x7fffffff);
    rep_t sign = (rep_t)(in.bits ^ x) << 32;
    int adjust = exponentBias - 127;
    if (x >= UINT32_C(0x7f800000))
        adjust = maxExponent - 255;
    else if (x < UINT32_C(0x00800000))
    {
        if (!x)
            return fromRep(sign);
        if (x < 256)
        {
            x <<= 16;
            adjust -= 16;
        }
        while (x < UINT32_C(0x00800000))
        {
            x <<= 1;
            --adjust;
        }
    }
    /* Preserve every fraction bit, including the signaling NaN bit. */
    rep_t magnitude = ((rep_t)x << 29) + ((rep_t)adjust << significandBits);
    return fromRep(sign | magnitude);
}
