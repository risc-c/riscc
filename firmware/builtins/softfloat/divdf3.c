#include "df.h"

#if defined(__RISCC_FULL__) && __RISCC_XLEN__ == 32
/* Preserve the widening multiply across optimization: extended products
 * otherwise turn into full 64-by-64 library calls on size builds. */
static __attribute__((noinline)) rep_t product32(uint32_t x, uint32_t y)
{
    return (rep_t)x * y;
}
#endif

COMPILER_RT_ABI double __divdf3(double a, double b)
{
    rep_t x = toRep(a) & absMask;
    rep_t y = toRep(b) & absMask;
    rep_t sign = (toRep(a) ^ toRep(b)) & signBit;
    if (x > infRep)
        return fromRep(toRep(a) | quietBit);
    if (y > infRep)
        return fromRep(toRep(b) | quietBit);
    if (x == infRep || !y)
        return fromRep(x && y != infRep ? sign | infRep : qnanRep);
    if (!x || y == infRep)
        return fromRep(sign);

    int exponent = unpack_df(&x) - unpack_df(&y) + (exponentBias - 1);
    unsigned int sign_high = (unsigned int)(sign >> 48);
    if (y == implicitBit)
        return __riscc_df_pack(sign_high, exponent, x << 2);

    /* Remove the implicit one, doubling the dividend if x/y < 1. */
    rep_t remainder = x - y;
    if (remainder & signBit)
    {
        remainder += x;
        --exponent;
    }
    x = remainder;
    if (!x)
        return __riscc_df_pack(sign_high, exponent, implicitBit << 2);

#if defined(__RISCC_FULL__) && __RISCC_XLEN__ == 32
    /* Write d = y / 2^53, in [1/2,1). Estimate 1/d in Q16 from the
     * top 16 bits, then take one Newton step r *= 2 - d*r in Q30.
     * Truncating d and the initial division gives relative error below
     * 3*2^-16. The step squares it; rounding the Q31 correction and
     * Q30 result adds less than 2^-29 + 2^-30. Thus absolute error in
     * the quotient is below 2^-27 even allowing 2^-30 for numerator
     * truncation. Each 27-bit digit needs at most one fixup. */
    uint32_t high = (uint32_t)(y >> 21);
    uint32_t r = UINT32_MAX / (high >> 16);
    uint32_t correction = -(uint32_t)(product32(r, high) >> 17);
    r = (uint32_t)(product32(r, correction) >> 17);
    rep_t quotient = 1;
    for (int i = 0; i < 2; ++i)
    {
        uint32_t digit = (uint32_t)(product32((uint32_t)(x >> 21), r) >> 35);
        /* The estimated residual is in (-y, 2*y), so the low 64 bits
         * suffice even when the shifted dividend and product wrap. */
        rep_t product = product32((uint32_t)y, digit);
        uint32_t upper = (uint32_t)(x >> 5) - (uint32_t)(y >> 32) * digit;
        x = (((rep_t)upper << 32) | ((uint32_t)x << 27)) - product;
        if (x & signBit)
        {
            --digit;
            x += y;
        }
        else if (x >= y)
        {
            ++digit;
            x -= y;
        }
        quotient = (quotient << 27) | digit;
    }
#else
    /* The leading digit is known. Each subsequent digit leaves a
     * remainder below y, so twice it fits in a signed 64-bit integer.
     * Stop after the guard bit; any nonzero remainder supplies sticky. */
    rep_t quotient = implicitBit << 2;
    for (rep_t bit = implicitBit << 1; bit > 1 && x; bit >>= 1)
    {
        x <<= 1;
        srep_t difference = (srep_t)x - (srep_t)y;
        if (difference >= 0)
        {
            quotient |= bit;
            x = difference;
        }
    }
#endif
    return __riscc_df_pack(sign_high, exponent, quotient | (x != 0));
}
