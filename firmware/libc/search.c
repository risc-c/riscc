#include <stddef.h>

void *bsearch(const void *key, const void *base, size_t nmemb, size_t size,
    int (*compar)(const void *, const void *))
{
    const unsigned char *items = (const unsigned char *)base;

    while (nmemb)
    {
        size_t half = nmemb / 2u;
        const void *item = items + half * size;
        int order = compar(key, item);
        if (!order)
            return (void *)item;
        if (order < 0)
        {
            nmemb = half;
        }
        else
        {
            items = (const unsigned char *)item + size;
            nmemb -= half + 1u;
        }
    }
    return (void *)0;
}

static void swap_items(unsigned char *a, unsigned char *b, size_t size)
{
    for (size_t byte = 0; byte < size; ++byte)
    {
        unsigned char swap = a[byte];
        a[byte] = b[byte];
        b[byte] = swap;
    }
}

void qsort(void *base, size_t nmemb, size_t size,
    int (*compar)(const void *, const void *))
{
    unsigned char *first = base;

    if (!size || nmemb < 2)
        return;
    unsigned char *end = first + nmemb * size;
#if defined(__OPTIMIZE_SIZE__)
    /* Selection sort needs at most one record swap per pass. */
    for (; first + size != end; first += size)
    {
        unsigned char *least = first;
        for (unsigned char *scan = first + size; scan != end; scan += size)
            if (compar(scan, least) < 0)
                least = scan;
        if (least != first)
            swap_items(first, least, size);
    }
#else
    /* Shell sort with odd gaps, ending in an ordinary insertion pass. */
    size_t gap = ((nmemb - 1) >> 1) | 1u;
    for (;;)
    {
        size_t step = gap * size;
        unsigned char *start = first + step;
        for (unsigned char *scan = start; scan != end; scan += size)
        {
            for (unsigned char *item = scan; item >= start; item -= step)
            {
                unsigned char *prev = item - step;
                if (compar(item, prev) >= 0)
                    break;
                swap_items(item, prev, size);
            }
        }
        if (gap == 1)
            return;
        gap = (gap >> 1) | 1u;
    }
#endif
}
