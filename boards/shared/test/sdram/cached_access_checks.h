/* Shared CPU/cache checks for simulation and physical boards. */
#ifndef SDRAM_CACHED_ACCESS_CHECKS_H
#define SDRAM_CACHED_ACCESS_CHECKS_H
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;
#define MEM ((volatile u32 *)0x10000000u)
#define LED (*(volatile u32 *)0xfffffff0u)
/* Each test program supplies its own failure reporting. */
static void fail(void);
static void check(u32 got, u32 want) { if (got != want) fail(); }

static void test_native_arithmetic(void)
{
    static const u32 products[][3] = {
        {0x00000000u, 0xffffffffu, 0x00000000u},
        {0x00000001u, 0xffffffffu, 0xffffffffu},
        {0xffffffffu, 0xffffffffu, 0x00000001u},
        {0x00010001u, 0x00010001u, 0x00020001u},
        {0xffff0001u, 0x00010001u, 0x00000001u},
        {0x80000000u, 0x00000003u, 0x80000000u},
        {0x12345678u, 0x9abcdef0u, 0x242d2080u},
        {0xdeadbeefu, 0x76543210u, 0xaa929cf0u},
        {0x0000ffffu, 0x0000ffffu, 0xfffe0001u},
        {0xffff0000u, 0x00010001u, 0xffff0000u},
        {0x80008000u, 0x80008000u, 0x40000000u},
        {0x55555555u, 0xaaaaaaaau, 0x71c71c72u},
    };
    for (u32 i = 0; i < sizeof(products) / sizeof(products[0]); ++i) {
        u32 result;
        /* Execute the instruction even when the compiler knows its inputs. */
        __asm__ volatile("MUL %0, %1, %2" : "=r"(result)
                         : "r"(products[i][0]), "r"(products[i][1]));
        check(result, products[i][2]);
    }

    /* Check every fast immediate count with independent expected results. */
    const u32 value = 0x87654321u;
#define CHECK_SHIFT(count, left, logical, arithmetic) do { \
    u32 result; \
    __asm__ volatile("SLLI %0, %1, " #count : "=r"(result) : "r"(value)); \
    check(result, left); \
    __asm__ volatile("SRLI %0, %1, " #count : "=r"(result) : "r"(value)); \
    check(result, logical); \
    __asm__ volatile("SRAI %0, %1, " #count : "=r"(result) : "r"(value)); \
    check(result, arithmetic); \
} while (0)
    CHECK_SHIFT(1, 0x0eca8642u, 0x43b2a190u, 0xc3b2a190u);
    CHECK_SHIFT(2, 0x1d950c84u, 0x21d950c8u, 0xe1d950c8u);
    CHECK_SHIFT(3, 0x3b2a1908u, 0x10eca864u, 0xf0eca864u);
    CHECK_SHIFT(4, 0x76543210u, 0x08765432u, 0xf8765432u);
    CHECK_SHIFT(5, 0xeca86420u, 0x043b2a19u, 0xfc3b2a19u);
    CHECK_SHIFT(6, 0xd950c840u, 0x021d950cu, 0xfe1d950cu);
    CHECK_SHIFT(7, 0xb2a19080u, 0x010eca86u, 0xff0eca86u);
    CHECK_SHIFT(8, 0x65432100u, 0x00876543u, 0xff876543u);
#undef CHECK_SHIFT
}

static void test_cached_accesses(void)
{
    for (u32 i = 0; i < 40; ++i) MEM[i] = 0xa5000000u + i;
    volatile u32 *p = MEM + 0x4000;
    for (u32 i = 0; i < 16; ++i) p[i] = 0x12340000u + i;
    LED = 1;
    check(p[0], 0x12340000u);
    LED = 2;
    /* Keep warm reads within the first 64-byte RC32 cache line. */
    for (u32 repeat = 0; repeat < 4; ++repeat)
        for (u32 i = 0; i < 16; ++i) check(p[i], 0x12340000u + i);
    LED = 3;
    ((volatile u8 *)p)[1] = 0xabu;
    ((volatile u16 *)p)[1] = 0xcdefu;
    check(p[0], 0xcdefab00u);
    check(((volatile u8 *)p)[1], 0xabu);
    check(((volatile u16 *)p)[1], 0xcdefu);
    LED = 4;
    /* A distant address with the same cache index forces eviction. */
    p[0x10000] = 0x76543210u;
    check(p[0x10000], 0x76543210u);
    check(p[0], 0xcdefab00u);
    LED = 5;
    /* Scattered full-width, byte and halfword accesses across rows/banks. */
    for (u32 i = 0; i < 128; ++i) {
        u32 offset = 0x80000u + ((i * 73u) & 127u) * 0x401u;
        MEM[offset] = 0x89120000u + i;
        ((volatile u8 *)&MEM[offset])[0] = (u8)(i ^ 0x5au);
        ((volatile u16 *)&MEM[offset])[1] = (u16)(0xdead ^ i);
    }
    for (u32 i = 0; i < 128; ++i) {
        u32 offset = 0x80000u + ((i * 73u) & 127u) * 0x401u;
        check(MEM[offset], ((0xdeadu ^ i) << 16) | (i ^ 0x5au));
    }
}

#endif
