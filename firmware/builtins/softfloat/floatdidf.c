#include "int_lib.h"

COMPILER_RT_ABI double __floatundidf(du_int);

COMPILER_RT_ABI double __floatdidf(di_int value)
{
    if (value < 0)
        return -__floatundidf(-(du_int)value);
    return __floatundidf(value);
}
