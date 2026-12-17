#include "df.h"

int __riscc_df_normalize(rep_t *value)
{
    rep_t x = *value;
    int exponent = 1;
    while (x < (implicitBit >> 15))
    {
        x <<= 16;
        exponent -= 16;
    }
    while (x < implicitBit)
    {
        x <<= 1;
        --exponent;
    }
    *value = x;
    return exponent;
}

__attribute__((noinline)) double __riscc_df_pack(
    unsigned int sign_high, int exponent, rep_t extended)
{
    rep_t sign = (rep_t)sign_high << 48;
    if (exponent >= maxExponent - 1)
        return fromRep(sign | infRep);
    if (exponent < -significandBits - 1)
        return fromRep(sign);

    /* Keep discarded bits sticky across gradual underflow. The leading
     * bit supplies the last unit of exponent, including a rounding carry
     * out of the largest subnormal or into infinity. */
    unsigned int sticky = 0;
    while (exponent < 0)
    {
        sticky |= (unsigned int)extended;
        extended >>= 1;
        ++exponent;
    }
    unsigned int low = (unsigned int)extended | (sticky & 1);
    rep_t rounded = (extended >> 2) + ((low & 3) + ((low >> 2) & 1) > 2);
    return fromRep((sign | ((rep_t)exponent << significandBits)) + rounded);
}

COMPILER_RT_ABI double __muldf3(double a, double b)
{
    rep_t x = toRep(a) & absMask;
    rep_t y = toRep(b) & absMask;
    rep_t sign = (toRep(a) ^ toRep(b)) & signBit;
    int ex = x >> significandBits;
    int ey = y >> significandBits;
    if ((unsigned)(ex - 1) >= maxExponent - 1 ||
        (unsigned)(ey - 1) >= maxExponent - 1)
    {
        if (x > infRep)
            return fromRep(toRep(a) | quietBit);
        if (y > infRep)
            return fromRep(toRep(b) | quietBit);
        if (ex == maxExponent || ey == maxExponent)
            return fromRep(x && y ? sign | infRep : qnanRep);
        if (!x || !y)
            return fromRep(sign);
    }

    int exponent = unpack_df(&x) + unpack_df(&y) - (exponentBias + 1);
    unsigned int sign_high = (unsigned int)(sign >> 48);
#if __RISCC_XLEN__ == 16
    if (y == implicitBit || x == implicitBit)
        return __riscc_df_pack(sign_high, exponent, (x | y) << 2);

    /* 52 + 52 + 11 + 3 - 64 = 54: the high half already carries the
     * guard bit and space for sticky. Only a product >= 2 needs shifting.
     *
     * A 32x32 product would pull in __muldi3. Accumulate native 16-bit
     * rows instead. Each sum is at most (B-1)^2 + 2*(B-1) = B^2-1.
     * Each row's low limb is final and only contributes to sticky. */
    typedef union
    {
        rep_t bits;
        uint16_t word[4];
    } words;
    words left = {x << 11}, right = {y << 3}, product = {0};
    unsigned int sticky = 0;
    for (int i = 0; i < 4; ++i)
    {
        uint32_t carry = 0;
        for (int j = 0; j < 4; ++j)
        {
            uint32_t sum = (uint32_t)left.word[i] * right.word[j] +
                product.word[j] + carry;
            if (j)
                product.word[j - 1] = (uint16_t)sum;
            else
                sticky |= (uint16_t)sum;
            carry = sum >> 16;
        }
        product.word[3] = (uint16_t)carry;
    }
    rep_t hi = product.bits | (sticky != 0);
    if (hi & (implicitBit << 3))
    {
        hi = (hi >> 1) | (hi & 1);
        ++exponent;
    }
    return __riscc_df_pack(sign_high, exponent, hi);
#else
    /* On RC32 use compiler-rt's widening products. Keep the low half
     * intact for normal rounding and fold it only for the shared packer. */
    rep_t hi, lo;
    if (x == implicitBit || y == implicitBit)
    {
        hi = x | y;
        lo = 0;
    }
    else
    {
        wideMultiply(x, y << 11, &hi, &lo);
        if (hi & implicitBit)
            ++exponent;
        else
            wideLeftShift(&hi, &lo, 1);
    }
    if ((unsigned)exponent >= maxExponent - 1)
    {
        rep_t extended = (hi << 2) | ((lo >> 63) << 1) | ((lo << 1) != 0);
        return __riscc_df_pack(sign_high, exponent, extended);
    }
    hi += (rep_t)exponent << significandBits;
    if ((lo & signBit) && ((lo << 1) || (hi & 1)))
        ++hi;
    return fromRep(sign | hi);
#endif
}
