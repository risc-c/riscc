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
    if ((s32)bits < 0x3f800000) /* negative or below one */
        return 0;
    if (bits >= 0x4f800000u) /* 2^32 or above */
        return ~(u32)0;

    /* Put the implicit one at bit 31, then truncate in a single direction. */
    unsigned shift = 127 + 31 - (bits >> 23);
    u32 magnitude = (bits << 8) | 0x80000000u;
    while (shift--)
        magnitude >>= 1;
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
