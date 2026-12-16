#define SINGLE_PRECISION
#include "fp_lib.h"
#include "fp_compare_impl.inc"

__attribute__((noinline)) CMP_RESULT __lesf2(float a, float b)
{
    return __leXf2__(a, b);
}

COMPILER_RT_ALIAS(__lesf2, __cmpsf2)
COMPILER_RT_ALIAS(__lesf2, __eqsf2)
COMPILER_RT_ALIAS(__lesf2, __ltsf2)
COMPILER_RT_ALIAS(__lesf2, __nesf2)

CMP_RESULT __gesf2(float a, float b)
{
    /* Preserve ordered comparisons but reverse the result for NaNs. */
    return -__lesf2(b, a);
}

COMPILER_RT_ALIAS(__gesf2, __gtsf2)

CMP_RESULT __unordsf2(float a, float b)
{
    return __unordXf2__(a, b);
}
