#include <stdarg.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>

#include "test.h"

static int format_with_va(char *out, size_t size, const char *format, ...)
{
    int result;
    va_list arguments;
    va_start(arguments, format);
    result = vsnprintf(out, size, format, arguments);
    va_end(arguments);
    return result;
}

static void check_decimal(unsigned long value)
{
    char text[11];
    unsigned long parsed = 0;
    int count = snprintf(text, sizeof(text), "%lu", value);
    int i;

    CHECK(count > 0 && count <= 10 && !text[count], 16);
    CHECK(count == 1 || text[0] != '0', 17);
    for (i = 0; i < count; ++i)
    {
        unsigned int digit = (unsigned char)text[i] - '0';
        CHECK(digit < 10, 18);
        CHECK(parsed < 429496729UL ||
            (parsed == 429496729UL && digit <= 5), 19);
        parsed = parsed * 10UL + digit;
    }
    CHECK(parsed == value, 20);
}

int main(void)
{
    char small[6];
    char full[32];
    char untouched = 'x';
    char one = 'x';
    unsigned long power = 1;
    unsigned int i;

    CHECK(snprintf(small, sizeof(small), "%05d %s", -12, "xy") == 8, 1);
    CHECK(!strcmp(small, "-0012"), 2);
    CHECK(snprintf(&untouched, 0, "abc") == 3 && untouched == 'x', 3);
    CHECK(sprintf(full, "%-4c:%04x:%X:%lu", 'A', 0x2a, 0x2a,
        123456789UL) == 22,
        4);
    CHECK(!strcmp(full, "A   :002a:2A:123456789"), 5);
    CHECK(format_with_va(full, sizeof(full), "%ld/%u/%%", -2147483647L,
        65535u) == 19,
        6);
    CHECK(!strcmp(full, "-2147483647/65535/%"), 7);
    CHECK(snprintf(full, sizeof(full), "%p", (void *)0x1234u) == 4 &&
        !strcmp(full, "1234"),
        8);
    CHECK(snprintf(full, sizeof(full), "%-5s:%3i:%-04u", "x", -7, 12u) ==
        14 && !strcmp(full, "x    : -7:12  "),
        9);
    CHECK(snprintf(full, sizeof(full), "%p", (void *)0) == 4 &&
        !strcmp(full, "0000"),
        10);
    CHECK(snprintf(&one, 1, "x") == 1 && !one, 11);
    CHECK(snprintf(full, sizeof(full), "A%cB", 0) == 3 &&
        full[0] == 'A' && !full[1] && full[2] == 'B' && !full[3], 12);
    CHECK(snprintf(full, sizeof(full), "%ld/%lu", LONG_MIN, ULONG_MAX) ==
        22 && !strcmp(full, "-2147483648/4294967295"), 13);
    CHECK(snprintf(full, sizeof(full), "%5s", (char *)0) == 6 &&
        !strcmp(full, "(null)"), 14);
    CHECK(snprintf(full, sizeof(full), "%-6d", -12) == 6 &&
        !strcmp(full, "-12   "), 15);

    CHECK(snprintf(full, sizeof(full), "%0-5d:%-05i:%0d:%02d", -9, -8,
        -7, -123) == 19 && !strcmp(full, "-9   :-8   :-7:-123"), 21);
    CHECK(snprintf(full, sizeof(full), "%012ld:%-12ld", LONG_MIN, LONG_MIN)
        == 25 && !strcmp(full, "-02147483648:-2147483648 "), 22);
    small[4] = 'x';
    CHECK(snprintf(small, 4, "%020ld", LONG_MIN) == 20 &&
        !strcmp(small, "-00") && small[4] == 'x', 23);
    CHECK(format_with_va(full, sizeof(full), "%03s:%-3s:%03c:%03%", "",
        "", 'x') == 15 && !strcmp(full, "   :   :  x:  %"), 24);
    CHECK(format_with_va(full, sizeof(full), "%-p:%05q:%", (void *)1) == 9
        && !strcmp(full, "1   :%q:%"), 25);
    CHECK(snprintf(NULL, 0, "prefix%06d tail", -3) == 17, 26);

    /* Unknown and incomplete conversions do not consume arguments. */
    CHECK(format_with_va(full, sizeof(full), "%08q:%li:%X:%-05l", -7L, 42u)
        == 10 && !strcmp(full, "%q:-7:2A:%"), 27);
    CHECK(snprintf(full, sizeof(full), "%-0-05s:%03c:%s", "", 0, "x") == 11
        && !memcmp(full, "     :  \0:x", 12), 28);
    CHECK(snprintf(full, sizeof(full), "%0ld:%lu", LONG_MIN, ULONG_MAX)
        == 22 && !strcmp(full, "-2147483648:4294967295"), 29);
    CHECK(snprintf(full, sizeof(full), "%l") == 1 && !strcmp(full, "%"), 30);

    CHECK(snprintf(full, sizeof(full), "%s%-s%s%c", "", "", "", 'x') == 1
        && !strcmp(full, "x"), 31);

    /* Decimal boundaries and correction cases, checked without division. */
    for (i = 0; i < 10; ++i)
    {
        check_decimal(power - 1);
        check_decimal(power);
        check_decimal(power + 1);
        power *= 10UL;
    }
    check_decimal(0x55555555UL);
    check_decimal(0xaaaaaaaaUL);
    check_decimal(0x80000000UL);
    check_decimal(ULONG_MAX - 1);
    check_decimal(ULONG_MAX);
    pass();
}
