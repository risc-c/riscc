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

void qsort(void *base, size_t nmemb, size_t size,
    int (*compar)(const void *, const void *))
{
    unsigned char *first = base;

    if (!size || nmemb < 2)
        return;
    unsigned char *end = first + nmemb * size;
    for (; first + size != end; first += size)
    {
        unsigned char *least = first;
        for (unsigned char *scan = first + size; scan != end; scan += size)
            if (compar(scan, least) < 0)
                least = scan;
        if (least != first)
        {
            for (size_t byte = 0; byte < size; ++byte)
            {
                unsigned char swap = first[byte];
                first[byte] = least[byte];
                least[byte] = swap;
            }
        }
    }
}
