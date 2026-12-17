#ifndef RISCC_DF_H
#define RISCC_DF_H

#define DOUBLE_PRECISION
#include "fp_lib.h"

/* The only nonzero finite inputs needing normalization are subnormals.
 * Return their effective biased exponent and restore the implicit bit. */
__attribute__((visibility("hidden"))) int __riscc_df_normalize(rep_t *value);

/* Shared definitions live in muldf3.c. Pass just the top word of the
 * sign, not an entire binary64 argument. The exponent is biased minus
 * one: the normalized significand supplies that unit after removing the
 * guard and sticky bits. */
__attribute__((visibility("hidden"))) double __riscc_df_pack(
    unsigned int sign_high, int exponent, rep_t extended);

static inline __attribute__((always_inline)) int unpack_df(rep_t *value)
{
    int field = *value >> significandBits;
    if (!field)
        return __riscc_df_normalize(value);
    *value = (*value & significandMask) | implicitBit;
    return field;
}

#endif
