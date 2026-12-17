typedef __UINT32_TYPE__ u32;
typedef __INT32_TYPE__ s32;

typedef union
{
    u32 bits;
    float value;
} float_bits;

__attribute__((noinline)) u32 __fixunssfsi(float value)
{
    u32 bits = (float_bits){.value = value}.bits;
    /* Sign extension puts negative inputs below the valid exponent range.
       With the implicit one at bit 31, valid shifts are -31 through 0. */
    int shift = ((s32)bits >> 23) - (127 + 31);
    if ((unsigned)-shift > 31)
        return shift > 0 ? ~(u32)0 : 0;

    u32 magnitude = (bits << 8) | 0x80000000u;
    if (shift)
    {
        do
        {
            magnitude >>= 1;
        } while (++shift);
    }
    return magnitude;
}

s32 __fixsfsi(float value)
{
    u32 bits = (float_bits){.value = value}.bits;
    u32 absolute = bits & 0x7fffffffu;
    /* Match compiler-rt: saturate at exponent 32, not 31. */
    if (absolute >= 0x4f800000u)
        return (s32)bits < 0 ? (s32)0x80000000u : 0x7fffffff;
    u32 magnitude = __fixunssfsi((float_bits){.bits = absolute}.value);
    return (s32)bits < 0 ? -magnitude : magnitude;
}
