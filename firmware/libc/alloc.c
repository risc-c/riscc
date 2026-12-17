#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

struct free_block
{
    size_t total;
    struct free_block *next;
};

/* A zero-length sentinel outside the heap makes head insertion ordinary. */
static struct free_block head;

extern void *sbrk(ptrdiff_t increment);

/* One nonempty, word-aligned payload must hold the free-list link. */
_Static_assert(sizeof(struct free_block) == 2 * sizeof(size_t), "block layout");

/* Keep the free-list walk out of both calloc and realloc. */
__attribute__((noinline)) void *malloc(size_t size)
{
    const size_t mask = sizeof(size_t) - 1u;
    struct free_block **link = &head.next;
    struct free_block *block;

    if (!size)
        return (void *)0;
    /* Enforce the block limit before adding the header and rounding up,
     * so the size calculation cannot wrap, even with 16-bit size_t. */
    if (size > 32767u - sizeof(size_t) - mask)
    {
        errno = ENOMEM;
        return (void *)0;
    }
    size_t wanted = (size + sizeof(size_t) + mask) & ~mask;
    while ((block = *link) != NULL)
    {
        if (block->total >= wanted)
        {
            size_t remainder = block->total - wanted;
            if (remainder >= sizeof(struct free_block))
            {
                struct free_block *split =
                    (struct free_block *)((unsigned char *)block + wanted);
                split->total = remainder;
                split->next = block->next;
                *link = split;
                block->total = wanted;
            }
            else
                *link = block->next;
            return (unsigned char *)block + sizeof(size_t);
        }
        link = &block->next;
    }
    block = (struct free_block *)sbrk((ptrdiff_t)wanted);
    if (block == (struct free_block *)-1)
        return (void *)0;
    block->total = wanted;
    return (unsigned char *)block + sizeof(size_t);
}

/* Avoid duplicating the insertion walk at both free sites in realloc. */
__attribute__((noinline)) void free(void *ptr)
{
    if (!ptr)
        return;
    struct free_block *block =
        (struct free_block *)((unsigned char *)ptr - sizeof(size_t));
    struct free_block *previous = &head;
    struct free_block *next = head.next;
    while (next && (uintptr_t)next < (uintptr_t)block)
    {
        previous = next;
        next = next->next;
    }
    /* Only the neighbours can touch this block. Merge both when freeing
     * the gap between two runs, keeping subsequent list walks short. */
    if ((uintptr_t)previous + previous->total == (uintptr_t)block)
    {
        previous->total += block->total;
        block = previous;
    }
    else
        previous->next = block;
    if (next && (uintptr_t)block + block->total == (uintptr_t)next)
    {
        block->total += next->total;
        next = next->next;
    }
    block->next = next;
}

void *calloc(size_t nmemb, size_t size)
{
    size_t total;
    void *ptr;

    if (__builtin_mul_overflow(nmemb, size, &total))
    {
        errno = ENOMEM;
        return (void *)0;
    }
    ptr = malloc(total);
    return ptr ? memset(ptr, 0, total) : NULL;
}

void *realloc(void *ptr, size_t size)
{
    struct free_block *block;
    void *replacement;
    size_t old_size;

    if (!ptr)
        return malloc(size);
    if (!size)
    {
        free(ptr);
        return (void *)0;
    }
    block = (struct free_block *)((unsigned char *)ptr - sizeof(size_t));
    old_size = block->total - sizeof(size_t);
    if (size <= old_size)
        return ptr;
    replacement = malloc(size);
    if (!replacement)
        return (void *)0;
    memcpy(replacement, ptr, old_size);
    free(ptr);
    return replacement;
}
