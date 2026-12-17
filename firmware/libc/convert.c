#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>

static int digit_value(int c)
{
    if (c >= '0' && c <= '9')
        return c - '0';
    c |= 0x20;
    if (c >= 'a' && c <= 'z')
        return c - 'a' + 10;
    return -1;
}

static int skip_sign(const char **ptr)
{
    const char *scan = *ptr;
    int negative;

    while (isspace((unsigned char)*scan))
        ++scan;
    negative = *scan == '-';
    if (negative || *scan == '+')
        ++scan;
    *ptr = scan;
    return negative;
}

static unsigned long parse_integer(const char *nptr, char **endptr, int base,
    int is_signed)
{
    const char *scan = nptr;
    const char *first;
    unsigned long value = 0;
    unsigned long cutoff;
    unsigned long limit;
    unsigned int digit;
    int negative;

    if (base < 0 || base == 1 || base > 36)
    {
        errno = EINVAL;
        if (endptr)
            *endptr = (char *)nptr;
        return 0;
    }
    negative = skip_sign(&scan);
    if ((base == 0 || base == 16) && scan[0] == '0' &&
        (scan[1] == 'x' || scan[1] == 'X') &&
        (unsigned)digit_value((unsigned char)scan[2]) < 16u)
    {
        base = 16;
        scan += 2;
    }
    if (!base)
        base = *scan == '0' ? 8 : 10;
    first = scan;
    /* Check multiplication before adding the digit, so neither can wrap. */
    limit = is_signed ? (unsigned long)LONG_MAX + negative : ULONG_MAX;
    cutoff = limit / (unsigned long)base;
    while ((digit = digit_value((unsigned char)*scan)) < (unsigned int)base)
    {
        if (value > cutoff || value * (unsigned long)base > limit - digit)
        {
            /* Consume the rest, but never negate a saturated strtoul. */
            errno = ERANGE;
            value = limit;
            negative &= is_signed;
        }
        else
            value = value * (unsigned long)base + digit;
        ++scan;
    }
    if (endptr)
        *endptr = (char *)(scan == first ? nptr : scan);
    return negative ? 0UL - value : value;
}

unsigned long strtoul(const char *nptr, char **endptr, int base)
{
    return parse_integer(nptr, endptr, base, 0);
}

long strtol(const char *nptr, char **endptr, int base)
{
    return (long)parse_integer(nptr, endptr, base, 1);
}

int atoi(const char *nptr)
{
    return (int)atol(nptr);
}

long atol(const char *nptr)
{
    unsigned long value = 0;
    int negative = skip_sign(&nptr);
    unsigned long limit = (unsigned long)LONG_MAX + negative;

    for (;; ++nptr)
    {
        unsigned int digit = (unsigned char)*nptr - '0';
        if (digit > 9u)
            break;
        /* Both signed limits have the same decimal prefix. The final
         * multiply-add fits in unsigned long even for a digit of nine. */
        if (value > LONG_MAX / 10UL || value * 10UL + digit > limit)
        {
            errno = ERANGE;
            value = limit;
            break;
        }
        value = value * 10UL + digit;
    }
    return (long)(negative ? 0UL - value : value);
}

int abs(int value)
{
    return value < 0 ? -value : value;
}

long labs(long value)
{
    return value < 0 ? -value : value;
}

div_t div(int numer, int denom)
{
    div_t result;
    result.quot = numer / denom;
    result.rem = numer % denom;
    return result;
}

ldiv_t ldiv(long numer, long denom)
{
    ldiv_t result;
    result.quot = numer / denom;
    result.rem = numer % denom;
    return result;
}
