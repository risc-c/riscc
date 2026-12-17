#define DOUBLE_PRECISION
#include "fp_lib.h"

COMPILER_RT_ABI double __floatundidf(du_int value)
{
    if (!value)
        return 0.0;
    int exponent = exponentBias + 63 - 1;
    while (value < (REP_C(1) << 48))
    {
        value <<= 16;
        exponent -= 16;
    }
    while (!(value & signBit))
    {
        value <<= 1;
        --exponent;
    }

    /* The leading one supplies one exponent unit. Round the eleven
     * discarded bits to nearest-even, allowing carry into the exponent. */
    unsigned int low = (unsigned int)value;
    rep_t result = ((rep_t)exponent << significandBits) + (value >> 11);
    return fromRep(result + ((low & 2047) + ((low >> 11) & 1) > 1024));
}
