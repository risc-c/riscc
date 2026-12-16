#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

struct free_block
{
    size_t total;
    struct free_block *next;
};

static struct free_block *free_head;

extern void *sbrk(ptrdiff_t increment);

static size_t block_size(size_t size)
{
    const size_t mask = sizeof(size_t) - 1u;
    if (!size || size > SIZE_MAX - sizeof(size_t) - mask)
        return 0;
    size = (size + sizeof(size_t) + mask) & ~mask;
    // A freed allocation must hold both its size and the next-block pointer.
    return size < sizeof(struct free_block) ? sizeof(struct free_block) : size;
}

/* Keep the free-list walk out of both calloc and realloc. */
__attribute__((noinline)) void *malloc(size_t size)
{
    size_t wanted = block_size(size);
    struct free_block **link = &free_head;
    struct free_block *block;

    if (!wanted)
    {
        if (size)
            errno = ENOMEM;
        return (void *)0;
    }
    if (wanted > 32767u)
    {
        errno = ENOMEM;
        return (void *)0;
    }
    while ((block = *link) != NULL)
    {
        while (block->next &&
            (uintptr_t)block + block->total == (uintptr_t)block->next)
        {
            block->total += block->next->total;
            block->next = block->next->next;
        }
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

void free(void *ptr)
{
    struct free_block *block;
    struct free_block **link = &free_head;

    if (!ptr)
        return;
    block = (struct free_block *)((unsigned char *)ptr - sizeof(size_t));
    while (*link && (uintptr_t)*link < (uintptr_t)block)
        link = &(*link)->next;
    block->next = *link;
    *link = block;
}

void *calloc(size_t nmemb, size_t size)
{
    size_t total;
    void *ptr;

    if (size && nmemb > SIZE_MAX / size)
    {
        errno = ENOMEM;
        return (void *)0;
    }
    total = nmemb * size;
    ptr = malloc(total);
    if (ptr)
        memset(ptr, 0, total);
    return ptr;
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
    replacement = malloc(size);
    if (!replacement)
        return (void *)0;
    if (old_size > size)
        old_size = size;
    memcpy(replacement, ptr, old_size);
    free(ptr);
    return replacement;
}
