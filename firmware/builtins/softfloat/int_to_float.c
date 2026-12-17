typedef __UINT32_TYPE__ u32;
typedef __INT32_TYPE__ s32;

/* Keep one normalization and rounding path for both entry points. */
__attribute__((noinline)) float __floatunsisf(u32 value)
{
    union
    {
        u32 bits;
        float result;
    } out;

    /* The leading one will supply the last exponent unit when added. */
    unsigned exponent = 127 + 31 - 1;
    if (!value)
        return 0.0f;
    while (!(value & 0x80000000u))
    {
        value <<= 1;
        --exponent;
    }

    /* Exactly half rounds up only when the retained low bit is odd. */
    u32 mantissa = value >> 8;
    unsigned round = (unsigned)((value & 255) + (mantissa & 1));
    if (round > 128)
        ++mantissa;
    out.bits = ((u32)exponent << 23) + mantissa;
    return out.result;
}

float __floatsisf(s32 value)
{
    if (value < 0)
        return -__floatunsisf(-(u32)value);
    return __floatunsisf(value);
}
