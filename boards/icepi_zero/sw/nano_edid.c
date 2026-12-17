/* Icepi Zero: one 128-byte EDID base block, no runtime peripherals. */
#include <stdint.h>

#define GPIO (*(volatile unsigned *)0x8000)

enum { SDA = 1, SCL = 2, HPD = 4 };
enum { TX = 1, SDA_RELEASE = 2, SCL_RELEASE = 4, LED = 8 };
enum { DDC = TX | LED, IDLE = TX | SDA_RELEASE | SCL_RELEASE };
enum { VALID, BUS_ERROR, BAD_EDID };
static uint8_t block[128];
extern void uart_tx(unsigned c);

static void text(const char *s)
{
    while (*s)
        uart_tx(*s++);
}

static void hex(unsigned byte)
{
    static const char digits[] = "0123456789ABCDEF";
    uart_tx(digits[byte >> 4]);
    uart_tx(digits[byte & 15]);
}

/* The serial core takes 19 clocks per ADDI or branch. Leave at least
 * 5 us per half-period at 50 MHz, including on the shortest path. */
static void hold(void)
{
    for (unsigned i = 8; i; --i)
        __asm__ volatile ("" ::: "memory");
}

static int raise_clock(unsigned data)
{
    /* A store samples the pins before changing them. Repeat the same
     * output to sample SCL after release, including clock stretching. */
    unsigned high = DDC | SCL_RELEASE | data;
    GPIO = high;
    for (unsigned timeout = 4096; timeout; --timeout)
    {
        GPIO = high;
        if (GPIO & SCL)
        {
            hold();
            return 1;
        }
    }
    return 0;
}

/* Shift eight bits, then ACK. For reads, release SDA for the first eight
 * clocks and NACK only the final byte. Leave SCL low between bytes. */
static int transfer(unsigned out, int read, int last)
{
    unsigned in = 0;
    for (unsigned mask = 128; ; mask >>= 1)
    {
        int pull_low = mask ? !(out & mask) : read && !last;
        unsigned data = pull_low ? 0 : SDA_RELEASE;
        GPIO = DDC | data;
        hold();
        if (!raise_clock(data))
            return -1;
        GPIO = DDC | data; /* Capture SDA at the falling edge. */
        unsigned sample = GPIO & SDA;
        hold();
        if (!mask)
            return !read && sample ? -1 : (int)in;
        in = in + in + sample;
    }
}

static int start(void)
{
    if (!raise_clock(SDA_RELEASE))
        return 0;
    if (!(GPIO & SDA))
    {
        /* Clock out a stranded byte and ACK, then use the normal STOP/retry. */
        for (unsigned n = 9; n; --n)
        {
            GPIO = DDC | SDA_RELEASE;
            hold();
            if (!raise_clock(SDA_RELEASE) || (GPIO & SDA))
                break;
        }
        return 0;
    }
    GPIO = DDC | SCL_RELEASE;
    hold();
    GPIO = DDC;
    hold();
    return 1;
}

static int read_block(void)
{
    if (!start() || transfer(0xa0, 0, 0) < 0 || transfer(0, 0, 0) < 0)
        return BUS_ERROR;
    GPIO = DDC | SDA_RELEASE; /* Release SDA before the repeated START. */
    hold();
    if (!start() || transfer(0xa1, 0, 0) < 0)
        return BUS_ERROR;
    unsigned sum = 0;
    for (unsigned i = 0; i < sizeof block; ++i)
    {
        int byte = transfer(255, 1, i == sizeof block - 1);
        if (byte < 0)
            return BUS_ERROR;
        block[i] = byte;
        sum += byte;
    }
    if ((sum & 255) || block[0] || block[7])
        return BAD_EDID;
    for (unsigned i = 1; i < 7; ++i)
        if (block[i] != 255)
            return BAD_EDID;
    return VALID;
}

/* Four decimal digits suffice for EDID's 12-bit active pixel counts. */
static void pixels(unsigned value)
{
    static const unsigned place[] = {1000, 100, 10, 1};
    int started = 0;
    for (unsigned i = 0; i < 4; ++i)
    {
        unsigned digit = '0';
        while (value >= place[i])
        {
            value -= place[i];
            ++digit;
        }
        if (started || digit != '0' || i == 3)
        {
            uart_tx(digit);
            started = 1;
        }
    }
}

static void report(void)
{
    unsigned vendor = (block[8] << 8) | block[9];
    text("EDID OK ");
    for (unsigned i = 0; i < 3; ++i)
    {
        uart_tx('@' + ((vendor >> 10) & 31));
        vendor <<= 5;
    }
    uart_tx(' ');
    hex(block[11]);
    hex(block[10]);
    unsigned timing = 0;
    for (unsigned d = 54; d < 126; d += 18)
    {
        if (block[d] || block[d + 1])
        {
            if (!timing)
                timing = d;
        }
        else if (block[d + 3] == 0xfc)
        {
            uart_tx(' ');
            for (unsigned i = d + 5; i < d + 18 && block[i] >= ' ' && block[i] < 127; ++i)
                uart_tx(block[i]);
        }
    }
    text("\r\n");
    if (timing)
    {
        const uint8_t *d = block + timing;
        text("First timing: ");
        pixels(d[2] | ((d[4] & 0xf0u) << 4));
        uart_tx('x');
        pixels(d[5] | ((d[7] & 0xf0u) << 4));
        text("\r\n");
    }
    for (unsigned i = 0; i < sizeof block; ++i)
    {
        hex(block[i]);
        if ((i & 15) == 15)
            text("\r\n");
        else
            uart_tx(' ');
    }
}

int main(void)
{
    GPIO = IDLE;
    for (;;)
    {
        text("\r\nRC16 Nano EDID Reader\r\n");
        while (!(GPIO & HPD))
            ;

        int status = read_block();
        /* STOP, including after NACK. Always release both lines on timeout. */
        GPIO = DDC;
        hold();
        if (!raise_clock(0))
            status = BUS_ERROR;
        GPIO = IDLE;
        hold();

        if (status == VALID)
            report();
        else
            text(status == BAD_EDID ? "Bad EDID\r\n" : "DDC error\r\n");

        /* Repeat for late serial connections, but retry errors sooner. */
        for (unsigned n = status == VALID ? 10 : 1; n && (GPIO & HPD); --n)
            for (unsigned i = 30000; i && (GPIO & HPD); --i)
                ;
        if (status == VALID && !(GPIO & HPD))
            text("Disconnected\r\n");
    }
}
