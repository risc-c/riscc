#define DOUBLE_PRECISION
#include "fp_lib.h"

COMPILER_RT_ABI float __truncdfsf2(double value)
{
    rep_t bits = toRep(value);
    uint32_t sign = (uint32_t)(bits >> 32) & UINT32_C(0x80000000);
    int field = (int)((bits & absMask) >> significandBits);
    int exponent = field - (exponentBias - 127);
    uint32_t fraction = (uint32_t)(bits >> 27) & UINT32_C(0x01ffffff);
    uint32_t result;
    if (exponent >= 255)
    {
        result = UINT32_C(0x7f800000);
        if (field == maxExponent && (bits & significandMask))
            result |= UINT32_C(0x00400000) | (fraction >> 2);
    }
    else if (exponent < -23)
        result = 0;
    else
    {
        /* Retain guard and sticky before denormalizing at binary32 width. */
        unsigned int sticky = (bits & UINT32_C(0x07ffffff)) != 0;
        if (exponent < 1)
        {
            fraction |= UINT32_C(0x02000000);
            do
            {
                sticky |= (unsigned int)fraction;
                fraction >>= 1;
            } while (++exponent < 1);
            exponent = 0;
        }
        unsigned int low = (unsigned int)fraction | (sticky & 1);
        result = ((uint32_t)exponent << 23) + (fraction >> 2);
        result += (low & 3) + ((low >> 2) & 1) > 2;
    }
    union
    {
        uint32_t bits;
        float f;
    } out = {sign | result};
    return out.f;
}
