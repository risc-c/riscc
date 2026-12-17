#define DOUBLE_PRECISION
#include "fp_lib.h"

COMPILER_RT_ABI du_int __fixunsdfdi(double value)
{
    rep_t bits = toRep(value);
    int exponent = (int)((bits & absMask) >> significandBits) - exponentBias;
    if ((bits & signBit) || exponent < 0)
        return 0;
    if (exponent >= 64)
        return UINT64_MAX;

    /* Align the leading bit at bit 63, then truncate in one direction. */
    rep_t magnitude = (bits << 11) | signBit;
    int count = 63 - exponent;
    while (count >= 16)
    {
        magnitude >>= 16;
        count -= 16;
    }
    while (count--)
        magnitude >>= 1;
    return magnitude;
}
