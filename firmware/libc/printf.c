#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

typedef int (*format_put)(void *context, int character);

enum { PAD_SPACE = ' ', PAD_ZERO = '0', NUMBER_SIZE = 11 };

#if defined(__RISCC_RC32__) || defined(__OPTIMIZE_SIZE__)
static inline unsigned int decimal_digit(unsigned long *value)
{
    unsigned long number = *value;
#if defined(__RISCC_RC32__) && defined(__RISCC_FULL__) && !defined(__RISCC_MULLHU__)
    /* The shift/add reciprocal underestimates the quotient by at most one. */
    unsigned long q = (number >> 1) + (number >> 2);
    unsigned long r;
    q += q >> 4;
    q += q >> 8;
    q += q >> 16;
    q >>= 3;
    r = number - 10UL * q;
    *value = q + (r >= 10UL);
    return (unsigned int)(r >= 10UL ? r - 10UL : r);
#else
    *value = number / 10UL;
    return (unsigned int)(number % 10UL);
#endif
}
#endif

static int vformat(format_put put, void *context, const char *format,
    va_list arguments)
{
    int written = 0;

    for (;;)
    {
        char buffer[NUMBER_SIZE];
        const char *text = buffer;
        unsigned int length = 0;
        int left = 0;
        int pad = PAD_SPACE;
        unsigned int width = 0;
        int is_long = 0;
        int conversion;
        unsigned long number = 0;
        /* Decimal: 0 or -1 for a minus sign. Hex: offset for digits A-F. */
        int digit_mode = 0;

        conversion = (unsigned char)*format++;
        while (conversion != '%')
        {
            if (!conversion)
                return written;
            if (put(context, conversion) == EOF)
                return EOF;
            ++written;
            conversion = (unsigned char)*format++;
        }
        for (;;)
        {
            if (*format == '-')
                left = 1;
            else if (*format == '0')
                pad = PAD_ZERO;
            else
                break;
            ++format;
        }
        while (*format >= '0' && *format <= '9')
            width = width * 10 + *format++ - '0';
        if (*format == 'l')
        {
            is_long = 1;
            ++format;
        }
        conversion = (unsigned char)*format++;
        switch (conversion)
        {
        case '%':
        case 'c':
            buffer[0] = conversion == '%' ? '%' : va_arg(arguments, int);
            length = 1;
            pad = PAD_SPACE;
            goto emit;
        case 's':
            text = va_arg(arguments, char *);
            if (!text)
                text = "(null)";
            while (text[length])
                ++length;
            pad = PAD_SPACE;
            goto emit;
        case 'd':
        case 'i':
        {
            long value = is_long ? va_arg(arguments, long)
                    : va_arg(arguments, int);
            number = (unsigned long)value;
            if (value < 0)
            {
                digit_mode = -1;
                number = 0UL - number;
            }
            break;
        }
        case 'u':
        case 'x':
        case 'X':
            number = is_long ? va_arg(arguments, unsigned long)
                    : (unsigned long)va_arg(arguments, unsigned int);
            if (conversion != 'u')
                digit_mode = (conversion == 'X' ? 'A' : 'a') - 10;
            break;
        case 'p':
            number = (unsigned long)(uintptr_t)va_arg(arguments, void *);
            if (!width)
            {
                width = 4;
                pad = PAD_ZERO;
            }
            digit_mode = 'a' - 10;
            break;
        default:
            if (put(context, '%') == EOF)
                return EOF;
            ++written;
            /* Let the literal scanner handle the unknown byte or NUL. */
            --format;
            continue;
        }
        {
            char *end = buffer + sizeof(buffer);
            char *next = end;
#if defined(__OPTIMIZE_SIZE__) || defined(__RISCC_RC32__)
            /* Share digit emission for native-width numbers or compact builds. */
            do
            {
                unsigned int digit;
                if (digit_mode > 0)
                {
                    digit = (unsigned int)(number & 15UL);
                    number >>= 4;
                }
                else
                    digit = decimal_digit(&number);
                *--next = (char)(digit < 10u ? '0' + digit
                    : digit_mode + digit);
            } while (number);
#else
            if (digit_mode > 0)
            {
                do
                {
                    unsigned int digit = (unsigned int)(number & 15UL);
                    *--next = (char)(digit < 10u ? '0' + digit
                        : digit_mode + digit);
                    number >>= 4;
                } while (number);
            }
            else
            {
                /* At most nine subtractions per digit, no long division. */
                static const unsigned long places[] = {
                    10UL, 100UL, 1000UL, 10000UL, 100000UL, 1000000UL,
                    10000000UL, 100000000UL, 1000000000UL
                };
                unsigned int count = 0;
                /* Avoid unrolling nine wide comparisons. */
#pragma clang loop unroll(disable)
                while (count < sizeof(places) / sizeof(*places) &&
                    number >= places[count])
                    ++count;
                next = end - 1 - count;
                char *out = next;
                while (count)
                {
                    unsigned long place = places[--count];
                    char digit = '0';
                    while (number >= place)
                    {
                        number -= place;
                        ++digit;
                    }
                    *out++ = digit;
                }
                *out = (char)('0' + number);
            }
#endif
            if (digit_mode < 0)
            {
                /* Only leading zeros must go between the sign and digits. */
                if (!left && pad == PAD_ZERO && width)
                {
                    if (put(context, '-') == EOF)
                        return EOF;
                    ++written;
                    --width;
                }
                else
                    *--next = '-';
            }
            text = next;
            length = (unsigned int)(end - next);
        }
emit:
        {
            unsigned int remaining = width > length ? width : length;

            if (left)
                pad = PAD_SPACE;
            while (remaining)
            {
                int character = pad;
                if (length && (left || remaining == length))
                {
                    character = (unsigned char)*text++;
                    --length;
                }
                if (put(context, character) == EOF)
                    return EOF;
                ++written;
                --remaining;
            }
        }
    }
}

static int file_put(void *context, int character)
{
    return fputc(character, context);
}

struct string_sink
{
    char *next;
};

static int string_put(void *context, int character)
{
    struct string_sink *sink = (struct string_sink *)context;
    *sink->next++ = (char)character;
    return 0;
}

/* Reserve the terminator once. At speed levels, keep the limit invariant
 * so inlining can skip stores for count-only calls. */
struct bounded_sink
{
#if defined(__OPTIMIZE_SIZE__)
    char *next;
    size_t remaining;
#else
    char *string;
    size_t limit;
    size_t stored;
#endif
};

static int bounded_put(void *context, int character)
{
    struct bounded_sink *sink = (struct bounded_sink *)context;
#if defined(__OPTIMIZE_SIZE__)
    if (sink->remaining)
    {
        *sink->next++ = (char)character;
        --sink->remaining;
    }
#else
    if (sink->stored < sink->limit)
        sink->string[sink->stored++] = (char)character;
#endif
    return 0;
}

int vfprintf(FILE *stream, const char *format, va_list arguments)
{
    return vformat(file_put, stream, format, arguments);
}

int fprintf(FILE *stream, const char *format, ...)
{
    int result;
    va_list arguments;
    va_start(arguments, format);
    result = vfprintf(stream, format, arguments);
    va_end(arguments);
    return result;
}

static inline __attribute__((always_inline)) int format_stdout(
    const char *format, va_list arguments)
{
#if defined(__OPTIMIZE_SIZE__)
    /* Keep stdout-only links independent of the general stream wrapper. */
    return vformat(file_put, stdout, format, arguments);
#else
    return vfprintf(stdout, format, arguments);
#endif
}

int vprintf(const char *format, va_list arguments)
{
    return format_stdout(format, arguments);
}

int printf(const char *format, ...)
{
    int result;
    va_list arguments;
    va_start(arguments, format);
    result = format_stdout(format, arguments);
    va_end(arguments);
    return result;
}

int vsprintf(char *string, const char *format, va_list arguments)
{
    struct string_sink sink = {string};
    int result = vformat(string_put, &sink, format, arguments);
    *sink.next = '\0';
    return result;
}

int sprintf(char *string, const char *format, ...)
{
    int result;
    va_list arguments;
    va_start(arguments, format);
    result = vsprintf(string, format, arguments);
    va_end(arguments);
    return result;
}

int vsnprintf(char *string, size_t size, const char *format,
    va_list arguments)
{
#if defined(__OPTIMIZE_SIZE__)
    struct bounded_sink sink = {string, size ? size - 1 : 0};
    int result = vformat(bounded_put, &sink, format, arguments);
    if (size)
        *sink.next = '\0';
#else
    struct bounded_sink sink = {string, size ? size - 1 : 0, 0};
    int result = vformat(bounded_put, &sink, format, arguments);
    if (size)
        string[sink.stored] = '\0';
#endif
    return result;
}

int snprintf(char *string, size_t size, const char *format, ...)
{
    int result;
    va_list arguments;
    va_start(arguments, format);
    result = vsnprintf(string, size, format, arguments);
    va_end(arguments);
    return result;
}
