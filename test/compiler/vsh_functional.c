/* Functional compiler test for native register-count shifts and funnels. */

typedef unsigned int word_t;
typedef __UINT16_TYPE__ result_t;

#ifdef __RISCC_RC32__
# define SHIFT_BITS 32u
# define SHIFT_MASK 31u
#else
# define SHIFT_BITS 16u
# define SHIFT_MASK 15u
#endif

#define RESULT_WORD (*(volatile result_t *)0xfffeu)
#define CASES 8u
#define OPS 8u
#define COUNT_CASES (SHIFT_BITS + 4u)

static volatile word_t values[CASES] = {
#ifdef __RISCC_RC32__
    (word_t)0x00000000u, (word_t)0x00000001u, (word_t)0xffffffffu,
    (word_t)0x80000000u, (word_t)0x12345678u, (word_t)0x5a5a5a5au,
    (word_t)0x00f0f0f0u, (word_t)0xa55aa55au
#else
    (word_t)0x0000u, (word_t)0x0001u, (word_t)0xffffu,
    (word_t)0x8000u, (word_t)0x1234u, (word_t)0x5a5au,
    (word_t)0x00f0u, (word_t)0xa55au
#endif
};

static volatile word_t pairs[CASES] = {
#ifdef __RISCC_RC32__
    (word_t)0xffffffffu, (word_t)0x00000001u, (word_t)0x80000001u,
    (word_t)0x7fffffffu, (word_t)0xedcba987u, (word_t)0xa5a5a5a5u,
    (word_t)0x0f0f0f0fu, (word_t)0x55aa55aau
#else
    (word_t)0xffffu, (word_t)0x0001u, (word_t)0x8001u,
    (word_t)0x7fffu, (word_t)0xedcbu, (word_t)0xa5a5u,
    (word_t)0x0f0fu, (word_t)0x55aau
#endif
};

#include "vsh_expected.h"

static volatile word_t results[CASES * COUNT_CASES * OPS];

#ifdef __RISCC_RC32__
typedef __INT32_TYPE__ signed_word_t;
#else
typedef __INT16_TYPE__ signed_word_t;
#endif

static __attribute__((noinline)) word_t rotate_left(
    word_t value, unsigned int count)
{
    count &= SHIFT_MASK;
    if (count == 0u)
        return value;
    return (word_t)((value << count) | (value >> (SHIFT_BITS - count)));
}

static __attribute__((noinline)) word_t rotate_right(
    word_t value, unsigned int count)
{
    count &= SHIFT_MASK;
    if (count == 0u)
        return value;
    return (word_t)((value >> count) | (value << (SHIFT_BITS - count)));
}

static __attribute__((noinline)) word_t funnel_left(
    word_t left, word_t right, unsigned int count)
{
    count &= SHIFT_MASK;
    if (count == 0u)
        return left;
    return (word_t)((left << count) | (right >> (SHIFT_BITS - count)));
}

static __attribute__((noinline)) word_t funnel_right(
    word_t left, word_t right, unsigned int count)
{
    count &= SHIFT_MASK;
    if (count == 0u)
        return left;
    return (word_t)((left >> count) | (right << (SHIFT_BITS - count)));
}

static __attribute__((noinline)) void run_operations(void)
{
    unsigned int i;
    unsigned int j;
    for (i = 0u; i != CASES; ++i)
    {
        word_t value = values[i];
        word_t pair = pairs[i];
        for (j = 0u; j != COUNT_CASES; ++j)
        {
            unsigned int count = vsh_raw_counts[j] & SHIFT_MASK;
            signed_word_t signed_value = (signed_word_t)value;
            word_t alias = value;
            unsigned int base = (i * COUNT_CASES + j) * OPS;

            results[base + 0u] = (word_t)(value << count);
            results[base + 1u] = (word_t)(value >> count);
            results[base + 2u] = (word_t)(signed_value >> count);
            results[base + 3u] = rotate_left(value, count);
            results[base + 4u] = rotate_right(value, count);
            results[base + 5u] = funnel_left(value, pair, count);
            results[base + 6u] = funnel_right(value, pair, count);

            /* The value and count are the same live register candidate. */
            alias = (word_t)(alias << (alias & SHIFT_MASK));
            results[base + 7u] = alias;
        }
    }
}

static void fail(result_t code)
{
    RESULT_WORD = (result_t)(0xd000u | code);
    for (;;)
        ;
}

int main(void)
{
    unsigned int i;
    unsigned int j;
    run_operations();
    for (i = 0u; i != CASES; ++i)
    {
        for (j = 0u; j != COUNT_CASES * OPS; ++j)
        {
            if (results[i * COUNT_CASES * OPS + j] !=
                vsh_expected[i * COUNT_CASES * OPS + j])
            {
                /* Encode value, masked-count, and operation indices. */
                result_t code = (result_t)(((i & 7u) << 9) |
                    (((j / OPS) & 63u) << 3) | (j & 7u));
                fail(code);
            }
        }
    }
    RESULT_WORD = (result_t)0x600d;
    return 0;
}
