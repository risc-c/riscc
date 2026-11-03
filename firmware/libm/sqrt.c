#include <math.h>
#include <stdint.h>

#include "internal.h"
#include "arithmetic.h"
#include "shift.h"

static uint16_t significand_pair(
    const riscc_math_uint *significand, int position)
{
    if (position < 0)
        return position == -1 ? (significand->word[0] << 1) & 2 : 0;
    unsigned int index = (unsigned int)position / 16;
    unsigned int shift = (unsigned int)position % 16;
    uint16_t pair = significand->word[index] >> shift;
    if (shift == 15)
        pair |= significand->word[index + 1] << 1;
    return pair & 3;
}

static void scaled_square_root(const riscc_math_uint *significand,
    unsigned int precision, unsigned int words, riscc_math_uint *root,
    riscc_math_uint *remainder)
{
    int zero_bits = (int)precision - 1;
    int pair;

    *root = (riscc_math_uint){.limb = {0}};
    *remainder = (riscc_math_uint){.limb = {0}};

    /*
     * Compute floor(sqrt(significand << zero_bits)) one base-four digit at
     * a time. The small word loops avoid compiler-expanded 64-bit operations.
     */
    for (pair = (int)precision - 1; pair >= 0; --pair)
    {
        riscc_math_uint trial;
        uint16_t input_pair =
            significand_pair(significand, pair * 2 - zero_bits);

        __riscc_math_shift_left_two(remainder, words);
        remainder->word[0] |= (uint16_t)input_pair;
        /* Double the partial root and form 4*old_root+1 together.  The
         * initial incoming limb supplies the trial's low bit without
         * affecting the doubled root. */
        unsigned int previous = 1u << (8u * sizeof(unsigned int) - 2);
        for (unsigned int i = 0; i != words; ++i)
        {
            unsigned int current = root->limb[i];
            root->limb[i] = (current << 1) |
                (previous >> (8u * sizeof(unsigned int) - 1));
            trial.limb[i] = (current << 2) |
                (previous >> (8u * sizeof(unsigned int) - 2));
            previous = current;
        }
        if (__riscc_math_compare(remainder, &trial, words) >= 0)
        {
            __riscc_math_subtract(remainder, &trial, words);
            __riscc_math_increment(root, words);
        }
    }
}

float sqrtf(float value)
{
    riscc_float_shape shape = {value};
    uint16_t sign = shape.word[1] & UINT16_C(0x8000);
    uint32_t fraction = shape.bits & UINT32_C(0x007fffff);
    unsigned int exponent = (shape.word[1] >> 7) & 0xff;
    uint32_t significand;
    riscc_math_uint input = {.limb = {0}};
    riscc_math_uint root;
    riscc_math_uint remainder;
    int unbiased;

    if (exponent == 0xff)
    {
        if (fraction)
            shape.word[1] |= UINT16_C(0x0040);
        else if (sign)
            shape.bits = UINT32_C(0x7fc00000);
        return shape.value;
    }
    if (!exponent && !fraction)
        return value;
    if (sign)
    {
        shape.bits = UINT32_C(0x7fc00000);
        return shape.value;
    }

    if (exponent)
    {
        significand = UINT32_C(0x00800000) | fraction;
        unbiased = (int)exponent - 127;
    }
    else
    {
        significand = fraction;
        unbiased = -126;
        while (significand < UINT32_C(0x00800000))
        {
            significand <<= 1;
            --unbiased;
        }
    }
    if (unbiased % 2)
    {
        significand <<= 1;
        --unbiased;
    }

    input.word[0] = (uint16_t)significand;
    input.word[1] = (uint16_t)(significand >> 16);
    scaled_square_root(&input, 24, RISCC_MATH_FLOAT_WORDS, &root, &remainder);
    if (__riscc_math_compare(&remainder, &root, RISCC_MATH_FLOAT_WORDS) > 0)
        __riscc_math_increment(&root, RISCC_MATH_FLOAT_WORDS);

    unbiased /= 2;
    if (root.word[1] & UINT16_C(0x0100))
    {
        __riscc_math_shift_right_one(&root, RISCC_MATH_FLOAT_WORDS);
        ++unbiased;
    }
    shape.word[0] = root.word[0];
    shape.word[1] =
        (uint16_t)(unbiased + 127) << 7 | (root.word[1] & UINT16_C(0x007f));
    return shape.value;
}

double sqrt(double value)
{
    riscc_double_shape shape = {value};
    uint16_t sign = shape.word[3] & UINT16_C(0x8000);
    uint16_t fraction_high = shape.word[3] & UINT16_C(0x000f);
    unsigned int exponent = (shape.word[3] >> 4) & 0x7ff;
    riscc_math_uint input = {.limb = {0}};
    riscc_math_uint root;
    riscc_math_uint remainder;
    int unbiased;

    if (exponent == 0x7ff)
    {
        if (fraction_high || shape.word[2] || shape.word[1] || shape.word[0])
            shape.word[3] |= UINT16_C(0x0008);
        else if (sign)
        {
            shape.word[0] = 0;
            shape.word[1] = 0;
            shape.word[2] = 0;
            shape.word[3] = UINT16_C(0x7ff8);
        }
        return shape.value;
    }
    if (!(fraction_high || shape.word[2] || shape.word[1] || shape.word[0]) &&
        !exponent)
        return value;
    if (sign)
    {
        shape.word[0] = 0;
        shape.word[1] = 0;
        shape.word[2] = 0;
        shape.word[3] = UINT16_C(0x7ff8);
        return shape.value;
    }

    input.word[0] = shape.word[0];
    input.word[1] = shape.word[1];
    input.word[2] = shape.word[2];
    input.word[3] = fraction_high;
    if (exponent)
    {
        input.word[3] |= UINT16_C(0x0010);
        unbiased = (int)exponent - 1023;
    }
    else
    {
        unbiased = -1022;
        while (!(input.word[3] & UINT16_C(0x0010)))
        {
            __riscc_math_shift_left_one(&input, RISCC_MATH_WORDS);
            --unbiased;
        }
    }
    if (unbiased % 2)
    {
        __riscc_math_shift_left_one(&input, RISCC_MATH_WORDS);
        --unbiased;
    }

    scaled_square_root(&input, 53, RISCC_MATH_WORDS, &root, &remainder);
    if (__riscc_math_compare(&remainder, &root, RISCC_MATH_WORDS) > 0)
        __riscc_math_increment(&root, RISCC_MATH_WORDS);

    unbiased /= 2;
    if (root.word[3] & UINT16_C(0x0020))
    {
        __riscc_math_shift_right_one(&root, RISCC_MATH_WORDS);
        ++unbiased;
    }
    shape.word[0] = root.word[0];
    shape.word[1] = root.word[1];
    shape.word[2] = root.word[2];
    shape.word[3] =
        (uint16_t)(unbiased + 1023) << 4 | (root.word[3] & UINT16_C(0x000f));
    return shape.value;
}

long double sqrtl(long double value)
{
    return (long double)sqrt((double)value);
}
