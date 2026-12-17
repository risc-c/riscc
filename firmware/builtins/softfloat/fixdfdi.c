#define DOUBLE_PRECISION
#include "fp_lib.h"

COMPILER_RT_ABI du_int __fixunsdfdi(double);

COMPILER_RT_ABI di_int __fixdfdi(double value)
{
    rep_t bits = toRep(value);
    /* Match compiler-rt's ordered comparison with zero: a negative
     * NaN must not be negated before the unsigned conversion. */
    if ((bits & signBit) && (bits & absMask) <= infRep)
        return -__fixunsdfdi(fromRep(bits & absMask));
    return __fixunsdfdi(value);
}
