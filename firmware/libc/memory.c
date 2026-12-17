/* Minimal freestanding memory routines used by LLVM aggregate lowering. */

#include <stddef.h>
#include <stdint.h>

#if !defined(__RISCC_NANO__) && !defined(__RISCC_MIN__)
#include "word.h"
#endif

void *memchr(const void *source, int value, size_t count)
{
    const unsigned char *in = (const unsigned char *)source;
    unsigned char byte = (unsigned char)value;

#if defined(__RISCC_RC32__) && defined(__RISCC_FULL__) && \
    defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)
    /* Four lanes amortize the zero-byte test; two lanes do not. */
    if (count >= 2 * RISCC_WORD_SIZE)
    {
        while (!RISCC_WORD_ALIGNED(in))
        {
            if (*in == byte)
                return (void *)in;
            ++in;
            --count;
        }
        const riscc_word_t pattern = RISCC_WORD_ONES * byte;
        do
        {
            const riscc_word_t diff = *(const riscc_word_t *)in ^ pattern;
            if (RISCC_WORD_HAS_ZERO(diff))
                break; /* Resolve the first matching lane in the byte tail. */
            in += RISCC_WORD_SIZE;
            count -= RISCC_WORD_SIZE;
        } while (count >= RISCC_WORD_SIZE);
    }
#endif
    while (count--)
    {
        if (*in == byte)
            return (void *)in;
        ++in;
    }
    return (void *)0;
}

int memcmp(const void *left, const void *right, size_t count)
{
    const unsigned char *a = (const unsigned char *)left;
    const unsigned char *b = (const unsigned char *)right;

#ifdef RISCC_WORD_SIZE
    if (RISCC_WORD_ALIGNED((uintptr_t)a ^ (uintptr_t)b))
    {
        while (count && !RISCC_WORD_ALIGNED(a))
        {
            if (*a != *b)
                return (int)*a - (int)*b;
            ++a;
            ++b;
            --count;
        }
        /* A short prefix can exhaust count before alignment. Convert the
         * address via uintptr_t and only access words for a full remainder. */
        const riscc_word_t *aw = (const riscc_word_t *)(uintptr_t)a;
        const riscc_word_t *bw = (const riscc_word_t *)(uintptr_t)b;
        while (count >= RISCC_WORD_SIZE)
        {
            const riscc_word_t left_word = *aw;
            const riscc_word_t right_word = *bw;
            if (left_word != right_word)
#if defined(__OPTIMIZE_SIZE__)
                break; /* Reuse the byte tail to locate the first mismatch. */
#else
                return riscc_word_compare(left_word, right_word, 0);
#endif
            ++aw;
            ++bw;
            count -= RISCC_WORD_SIZE;
        }
        a = (const unsigned char *)aw;
        b = (const unsigned char *)bw;
    }
#endif

    while (count--)
    {
        if (*a != *b)
            return (int)*a - (int)*b;
        ++a;
        ++b;
    }
    return 0;
}

static inline void *copy_forward(void *destination, const void *source,
    size_t count, int unroll)
{
    unsigned char *out = destination;
    const unsigned char *in = source;
    (void)unroll;

#ifdef RISCC_WORD_SIZE
    if (RISCC_WORD_ALIGNED((uintptr_t)out ^ (uintptr_t)in))
    {
        while (count && !RISCC_WORD_ALIGNED(out))
        {
            *out++ = *in++;
            --count;
        }
        riscc_word_t *out_words = (riscc_word_t *)(uintptr_t)out;
        const riscc_word_t *in_words = (const riscc_word_t *)(uintptr_t)in;
#if defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)
        while (unroll && count >= 2 * RISCC_WORD_SIZE)
        {
            *out_words++ = *in_words++;
            *out_words++ = *in_words++;
            count -= 2 * RISCC_WORD_SIZE;
        }
#endif
        while (count >= RISCC_WORD_SIZE)
        {
            *out_words++ = *in_words++;
            count -= RISCC_WORD_SIZE;
        }
        out = (unsigned char *)out_words;
        in = (const unsigned char *)in_words;
    }
#endif

    while (count--)
        *out++ = *in++;
    return destination;
}

static void *move_forward(void *destination, const void *source, size_t count)
{
    return copy_forward(destination, source, count, 0);
}

#if defined(__OPTIMIZE_SIZE__) && defined(RISCC_WORD_SIZE)
/* Give memcpy the same entry point without imposing restrict on memmove. */
void *memcpy(void *restrict, const void *restrict, size_t)
    __attribute__((alias("move_forward")));
#else
void *memcpy(void *restrict destination, const void *restrict source,
    size_t count)
{
    return copy_forward(destination, source, count, 1);
}
#endif

void *memmove(void *destination, const void *source, size_t count)
{
    unsigned char *out = destination;
    const unsigned char *in = source;

    if ((uintptr_t)out < (uintptr_t)in)
#if defined(__OPTIMIZE_SIZE__) && defined(RISCC_WORD_SIZE) && defined(__clang__)
        [[clang::musttail]]
#endif
        return move_forward(out, in, count);
    if (out == in)
        return destination;

    out += count;
    in += count;
#ifdef RISCC_WORD_SIZE
    if (RISCC_WORD_ALIGNED((uintptr_t)out ^ (uintptr_t)in))
    {
        while (count && !RISCC_WORD_ALIGNED(out))
        {
            *--out = *--in;
            --count;
        }
        riscc_word_t *out_words = (riscc_word_t *)(uintptr_t)out;
        const riscc_word_t *in_words = (const riscc_word_t *)(uintptr_t)in;
        while (count >= RISCC_WORD_SIZE)
        {
            *--out_words = *--in_words;
            count -= RISCC_WORD_SIZE;
        }
        out = (unsigned char *)out_words;
        in = (const unsigned char *)in_words;
    }
#endif
    while (count--)
        *--out = *--in;
    return destination;
}

void *memset(void *destination, int value, size_t count)
{
    unsigned char *out = (unsigned char *)destination;

#ifdef RISCC_WORD_SIZE
    while (count && !RISCC_WORD_ALIGNED(out))
    {
        *out++ = (unsigned char)value;
        --count;
    }
    /* A nonempty word-sized remainder means the byte loop reached alignment.
     * Testing the remaining count avoids carrying an alignment flag out of
     * that loop, and avoids constructing a word fill for a short remainder. */
    if (count >= RISCC_WORD_SIZE)
    {
        riscc_word_t *out_words = (riscc_word_t *)out;
        riscc_word_t fill = (riscc_word_t)(unsigned char)value *
            RISCC_WORD_ONES;
#if defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)
        while (count >= 2 * RISCC_WORD_SIZE)
        {
            *out_words++ = fill;
            *out_words++ = fill;
            count -= 2 * RISCC_WORD_SIZE;
        }
#endif
        while (count >= RISCC_WORD_SIZE)
        {
            *out_words++ = fill;
            count -= RISCC_WORD_SIZE;
        }
        out = (unsigned char *)out_words;
    }
#endif

    while (count--)
        *out++ = (unsigned char)value;
    return destination;
}
