#define DOUBLE_PRECISION
#include "fp_lib.h"

/* Use the biased exponent minus one, with zero for subnormals. This keeps
 * subnormals aligned with the smallest normal throughout addition, and the
 * leading bit supplies the missing exponent unit when packing. */
static inline int unpack(rep_t *value)
{
    int field = *value >> significandBits;
    if (!field)
        return 0;
    *value = (*value & significandMask) | implicitBit;
    return field - 1;
}

COMPILER_RT_ABI double __adddf3(double a, double b)
{
    rep_t x = toRep(a) & absMask;
    rep_t y = toRep(b) & absMask;
    rep_t sign = toRep(a) & signBit;
    bool subtract = (toRep(a) ^ toRep(b)) & signBit;

    /* Preserve compiler-rt's NaN priority, including for __subdf3. */
    if (x > infRep)
        return fromRep(toRep(a) | quietBit);
    if (y > infRep)
        return fromRep(toRep(b) | quietBit);
    if (x == y && subtract)
        return fromRep(x == infRep ? qnanRep : 0);
    if (x < y)
    {
        rep_t tmp = x;
        x = y;
        y = tmp;
        sign = toRep(b) & signBit;
    }
    /* A raw gap of 56 guarantees an effective gap of at least 55 even
     * for subnormal y. Then y is below 1/4 ulp, the closest midpoint
     * for subtraction at a power of two. */
    int field = x >> significandBits;
    int other = y >> significandBits;
    if (field == maxExponent || field - other >= significandBits + 4 || !y)
        return fromRep(sign | x);

    int exponent = unpack(&x);
    int distance = exponent - unpack(&y);
    x <<= 3;
    y <<= 3;
    if (distance)
    {
        /* Skip whole 16-bit limbs on large alignments. Keep a separate
         * accumulator since the final single shifts only inspect bit 0. */
        uint16_t discarded = 0;
        while (distance >= 16)
        {
            discarded |= (uint16_t)y;
            y >>= 16;
            distance -= 16;
        }
        unsigned int sticky = discarded != 0;
        while (distance--)
        {
            sticky |= (unsigned int)y;
            y >>= 1;
        }
        y |= sticky & 1;
    }

    if (subtract)
    {
        x -= y;
        while (exponent >= 16 && x < ((implicitBit << 4) >> 16))
        {
            x <<= 16;
            exponent -= 16;
        }
        while (exponent && x < (implicitBit << 3))
        {
            x <<= 1;
            --exponent;
        }
    }
    else
    {
        x += y;
        if (x & (implicitBit << 4))
        {
            if (++exponent == maxExponent - 1)
                return fromRep(sign | infRep);
            x = (x >> 1) | (x & 1);
        }
    }

    /* RISC-C has fixed nearest-even rounding and no exception flags.
     * Adding the rounded significand also handles carry into infinity. */
    unsigned int low = (unsigned int)x;
    /* Add half an ulp for an odd retained bit, just under half for even. */
    rep_t rounded = (x + (3 + ((low >> 3) & 1))) >> 3;
    return fromRep(sign | (((rep_t)exponent << significandBits) + rounded));
}
