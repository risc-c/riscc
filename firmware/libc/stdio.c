/* Generic unbuffered streams backed by the selected RISC-C BSP console. */

#include <stdio.h>

struct riscc_FILE
{
    union
    {
        int (*put)(int character);
        int (*get)(void);
    };
};

static struct riscc_FILE input_stream = {.get = getchar};
static struct riscc_FILE output_stream = {.put = putchar};

FILE *const stdin = &input_stream;
FILE *const stdout = &output_stream;
FILE *const stderr = &output_stream;

int fputc(int character, FILE *stream)
{
    return stream->put(character);
}

int fgetc(FILE *stream)
{
    return stream->get();
}

int fputs(const char *string, FILE *stream)
{
    while (*string)
        if (fputc((unsigned char)*string++, stream) == EOF)
            return EOF;
    return 0;
}

char *fgets(char *string, int count, FILE *stream)
{
    char *next = string;

    if (count <= 0)
        return (char *)0;
    while (--count)
    {
        int character = fgetc(stream);
        if (character == EOF)
        {
            if (next == string)
                return (char *)0;
            break;
        }
        *next++ = (char)character;
        if (character == '\n')
            break;
    }
    *next = '\0';
    return string;
}
