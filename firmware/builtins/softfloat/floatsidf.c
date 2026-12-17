#include "int_lib.h"

COMPILER_RT_ABI double __floatunsidf(su_int);

COMPILER_RT_ABI double __floatsidf(si_int value)
{
    if (value < 0)
        return -__floatunsidf(-(su_int)value);
    return __floatunsidf(value);
}
