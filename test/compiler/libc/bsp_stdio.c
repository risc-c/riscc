#include <stdio.h>
#include <string.h>

#include "test.h"

static const unsigned char input[] = {'R', 'R', 'a', 'b', '\n', 0xff, 0, 'c'};
static unsigned int input_position;
static char output[8];
static unsigned int write_attempts;
static unsigned int output_length;

int putchar(int character)
{
    ++write_attempts;
    if (output_length == sizeof(output))
        return EOF;
    output[output_length++] = (char)character;
    return (unsigned char)character;
}

int getchar(void)
{
    if (input_position == sizeof(input))
        return EOF;
    return input[input_position++];
}

int puts(const char *string)
{
    while (*string)
        if (putchar((unsigned char)*string++) == EOF)
            return EOF;
    return putchar('\n') == EOF ? EOF : 0;
}

int main(void)
{
    char line[6] = "guard";
    const unsigned char expected[] = {0xff, 0, 'c', 0, 'd', 0};

    CHECK(getchar() == 'R' && fgetc(stdin) == 'R', 1);
    CHECK(putchar('x') == 'x', 2);
    CHECK(fputc('y', stderr) == 'y', 3);
    CHECK(fputs("z", stdout) == 0, 4);
    CHECK(puts("") == 0, 5);
    CHECK(output_length == 4 && !memcmp(output, "xyz\n", 4), 6);
    output_length = 0;
    CHECK(printf("%03d", -7) == 3, 7);
    CHECK(fprintf(stderr, ":%X", 42u) == 3, 8);
    CHECK(output_length == 6 && !memcmp(output, "-07:2A", 6), 9);

    CHECK(!fgets(line, -1, stdin) && !strcmp(line, "guard"), 10);
    CHECK(fgets(line, 1, stdin) == line && line[0] == 0, 11);
    CHECK(fgets(line, 3, stdin) == line && !strcmp(line, "ab"), 12);
    CHECK(fgets(line, sizeof(line), stdin) == line && !strcmp(line, "\n"), 13);
    /* EOF after data terminates the line; EOF before data leaves it alone. */
    CHECK(fgets(line, sizeof(line), stdin) == line &&
        !memcmp(line, expected, sizeof(line)), 14);
    CHECK(!fgets(line, sizeof(line), stdin) &&
        !memcmp(line, expected, sizeof(line)), 15);
    CHECK(fgetc(stdin) == EOF && !fgets(line, 2, stdin) &&
        !memcmp(line, expected, sizeof(line)), 16);

    write_attempts = 0;
    CHECK(fputs("abcd", stdout) == EOF && write_attempts == 3, 17);
    CHECK(output_length == sizeof(output) && !memcmp(output, "-07:2Aab", 8), 18);
    CHECK(fputs("", stdout) == 0 && fputc('!', stderr) == EOF, 19);
    write_attempts = 0;
    CHECK(fprintf(stderr, "%03d", -7) < 0 && write_attempts == 1, 20);
    CHECK(printf("text") < 0 && write_attempts == 2, 21);
    output_length = sizeof(output) - 1;
    CHECK(fprintf(stdout, "%s", "abc") < 0 && write_attempts == 4 &&
        output[sizeof(output) - 1] == 'a', 22);
    pass();
}
