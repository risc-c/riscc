/* Low 64 bits of a 64-by-64 product for speed-optimized RC32 Full. */

#if defined(__RISCC_FULL__) && !defined(__RISCC_MULLHU__) && \
    defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)

typedef __UINT32_TYPE__ u32;
typedef __UINT64_TYPE__ u64;

typedef union
{
    u64 value;
    struct
    {
        u32 low;
        u32 high;
    } words;
} wide_word;

__attribute__((visibility("hidden")))
u64 __riscc_muldi3_large(u64 left, u64 right)
{
    wide_word a = {.value = left};
    wide_word b = {.value = right};
    wide_word result;
    u32 a0 = a.words.low & 0xffffu;
    u32 a1 = a.words.low >> 16;
    u32 b0 = b.words.low & 0xffffu;
    u32 b1 = b.words.low >> 16;
    /* Recover the upper half of low*low from 16-bit partial products. */
    u32 low = a0 * b0;
    u32 middle = a1 * b0 + (low >> 16);
    u32 carry = middle >> 16;

    middle = (middle & 0xffffu) + a0 * b1;
    result.words.low = (middle << 16) | (low & 0xffffu);
    result.words.high = a1 * b1 + carry + (middle >> 16) +
                        a.words.low * b.words.high +
                        a.words.high * b.words.low;
    return result.value;
}

#endif
