#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>

typedef void (*format_put)(void *context, int character);

/* Standalone builds use C unless the library supplies the RC32 formatter. */
#if defined(RISCC_USE_RC32_VFORMAT) && defined(__RISCC_RC32__) && \
    defined(__RISCC_FULL__) && defined(__OPTIMIZE_SIZE__)
extern int vformat(format_put put, void *context, const char *format,
    va_list arguments) __asm__("__riscc_vformat")
    __attribute__((visibility("hidden")));
#else
static void put_character(format_put put, void *context, int character,
    int *count)
{
    put(context, character);
    ++*count;
}

#if defined(__OPTIMIZE_SIZE__)
/* The compact loop emits padding directly and buffers an optional sign. */
enum { PAD_SPACE = ' ', PAD_ZERO = '0', NUMBER_SIZE = 11 };
#else
enum { PAD_SPACE = 0, PAD_ZERO = 1, NUMBER_SIZE = 10 };

static void put_repeat(format_put put, void *context, int character, int count,
    int *written)
{
    while (count--)
        put_character(put, context, character, written);
}
#endif

static int vformat(format_put put, void *context, const char *format,
    va_list arguments)
{
    int written = 0;

#if defined(__OPTIMIZE_SIZE__)
    for (;;)
#else
    while (*format)
#endif
    {
        char buffer[NUMBER_SIZE];
        const char *text = buffer;
        unsigned int length = 0;
        int left = 0;
        int pad = PAD_SPACE;
        int width = 0;
        int is_long = 0;
        int conversion;
        unsigned long number = 0;
        unsigned int base = 10;
        int upper = 0;
        int negative = 0;

#if defined(__OPTIMIZE_SIZE__)
        conversion = (unsigned char)*format++;
        if (!conversion)
            break;
        if (conversion != '%')
        {
            do
            {
                put_character(put, context, conversion, &written);
                conversion = (unsigned char)*format++;
                if (!conversion)
                    return written;
            } while (conversion != '%');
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
#else
        if (*format != '%')
        {
            put_character(put, context, (unsigned char)*format++, &written);
            continue;
        }
        ++format;
        while (*format == '-' || *format == '0')
        {
            if (*format == '-')
                left = 1;
            else
                pad = PAD_ZERO;
            ++format;
        }
#endif
        while (*format >= '0' && *format <= '9')
            width = width * 10 + *format++ - '0';
        if (*format == 'l')
        {
            is_long = 1;
            ++format;
        }
        conversion = (unsigned char)*format;
        if (*format)
            ++format;
#if !defined(__OPTIMIZE_SIZE__)
        if (left)
            pad = PAD_SPACE;
#endif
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
            if (is_long)
            {
                long signed_value = va_arg(arguments, long);
                negative = signed_value < 0;
                number = negative ? 0UL - (unsigned long)signed_value
                        : (unsigned long)signed_value;
            }
            else
            {
                int signed_value = va_arg(arguments, int);
                negative = signed_value < 0;
                number = negative ? (unsigned long)(0u - (unsigned int)signed_value)
                        : (unsigned long)(unsigned int)signed_value;
            }
            break;
        case 'u':
        case 'x':
        case 'X':
            number = is_long ? va_arg(arguments, unsigned long)
                    : (unsigned long)va_arg(arguments, unsigned int);
            base = conversion == 'u' ? 10u : 16u;
            upper = conversion == 'X';
            break;
        case 'p':
            number = (unsigned long)(uintptr_t)va_arg(arguments, void *);
            if (!width)
            {
                width = 4;
                pad = PAD_ZERO;
            }
            base = 16;
            break;
        default:
            buffer[0] = '%';
            buffer[1] = conversion;
            length = conversion ? 2 : 1;
            width = 0;
            pad = PAD_SPACE;
            goto emit;
        }
        {
            char *next = buffer + sizeof(buffer);
            do
            {
                unsigned int digit;
                if (base == 16u)
                {
                    digit = (unsigned int)(number & 15UL);
                    number >>= 4;
                }
                else
                {
#if defined(__RISCC_RC32__) && defined(__RISCC_FULL__) && !defined(__RISCC_MULHU__)
                    // Native 32-bit arithmetic and wide immediate shifts avoid
                    // a general divider when no high product is available.
                    // This shift/add reciprocal is at
                    // most one below the quotient throughout the 32-bit range.
                    unsigned long q = (number >> 1) + (number >> 2);
                    unsigned long r;
                    q += q >> 4;
                    q += q >> 8;
                    q += q >> 16;
                    q >>= 3;
                    r = number - 10UL * q;
                    if (r >= 10UL)
                    {
                        ++q;
                        r -= 10UL;
                    }
                    digit = (unsigned int)r;
                    number = q;
#else
                    digit = (unsigned int)(number % 10UL);
                    number /= 10UL;
#endif
                }
                *--next = (char)(digit < 10u ? '0' + digit
                    : (upper ? 'A' : 'a') + digit - 10u);
            } while (number);
#if defined(__OPTIMIZE_SIZE__)
            if (negative)
            {
                /* Only leading zeros must go between the sign and digits. */
                if (!left && pad == PAD_ZERO)
                {
                    put_character(put, context, '-', &written);
                    if (width)
                        --width;
                }
                else
                    *--next = '-';
            }
#endif
            text = next;
            length = (unsigned int)((buffer + sizeof(buffer)) - next);
        }
emit:
        {
#if defined(__OPTIMIZE_SIZE__)
            unsigned int remaining = (unsigned int)width > length ?
                (unsigned int)width : length;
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
                put_character(put, context, character, &written);
                --remaining;
            }
#else
            int padding = width - (int)length - negative;
            if (padding < 0)
                padding = 0;
            if (negative && pad)
            {
                put_character(put, context, '-', &written);
                negative = 0;
            }
            if (!left)
                put_repeat(put, context, pad ? '0' : ' ', padding, &written);
            if (negative)
                put_character(put, context, '-', &written);
            while (length--)
                put_character(put, context, (unsigned char)*text++, &written);
            if (left)
                put_repeat(put, context, ' ', padding, &written);
#endif
        }
    }
    return written;
}
#endif

struct file_sink
{
    FILE *stream;
};

static void file_put(void *context, int character)
{
    fputc(character, ((struct file_sink *)context)->stream);
}

struct string_sink
{
    char *next;
};

static void string_put(void *context, int character)
{
    struct string_sink *sink = (struct string_sink *)context;
    *sink->next++ = (char)character;
}

/* Reserve the terminator once for the compact callback. At speed levels,
 * keep size invariant so inlining can skip stores for count-only calls. */
struct bounded_sink
{
#if defined(__OPTIMIZE_SIZE__)
    char *next;
    size_t remaining;
#else
    char *string;
    size_t size;
    size_t stored;
#endif
};

static void bounded_put(void *context, int character)
{
    struct bounded_sink *sink = (struct bounded_sink *)context;
#if defined(__OPTIMIZE_SIZE__)
    if (sink->remaining)
    {
        *sink->next++ = (char)character;
        --sink->remaining;
    }
#else
    if (sink->size && sink->stored + 1u < sink->size)
        sink->string[sink->stored++] = (char)character;
#endif
}

int vfprintf(FILE *stream, const char *format, va_list arguments)
{
    struct file_sink sink = {stream};
    return vformat(file_put, &sink, format, arguments);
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

int vprintf(const char *format, va_list arguments)
{
    return vfprintf(stdout, format, arguments);
}

int printf(const char *format, ...)
{
    int result;
    va_list arguments;
    va_start(arguments, format);
    result = vfprintf(stdout, format, arguments);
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
    struct bounded_sink sink = {string, size, 0};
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
