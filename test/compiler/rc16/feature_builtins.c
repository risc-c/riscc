#include "riscc_compiler_features.h"

u16 __udivhi3(u16, u16);
u16 __umodhi3(u16, u16);
u16 __udivmodhi4(u16, u16, u16 *);
u32 __riscc_udivmodhi(u16, u16);
u16 __mulhi3(u16, u16);
s16 __divhi3(s16, s16);
s16 __modhi3(s16, s16);
s16 __divmodhi4(s16, s16, s16 *);
u32 __riscc_divmodhi(s16, s16);
u16 __riscc_shlhi(u16, u16);
u16 __riscc_lshrhi(u16, u16);
s16 __riscc_ashrhi(s16, u16);

u32 __mulsi3(u32, u32);
s32 __ashlsi3(s32, int);
u32 __lshrsi3(u32, int);
s32 __ashrsi3(s32, int);
u32 __udivsi3(u32, u32);
u32 __umodsi3(u32, u32);
u32 __udivmodsi4(u32, u32, u32 *);
s32 __divsi3(s32, s32);
s32 __modsi3(s32, s32);
s32 __divmodsi4(s32, s32, s32 *);
s32 __negsi2(s32);

s64 __muldi3(s64, s64);
s64 __ashldi3(s64, int);
u64 __lshrdi3(u64, int);
s64 __ashrdi3(s64, int);
u64 __udivdi3(u64, u64);
u64 __umoddi3(u64, u64);
u64 __udivmoddi4(u64, u64, u64 *);
s64 __divdi3(s64, s64);
s64 __moddi3(s64, s64);
s64 __divmoddi4(s64, s64, s64 *);
s64 __negdi2(s64);
int __ucmpdi2(u64, u64);
int __cmpdi2(s64, s64);

#include "../wide_runtime.h"
#ifndef __RISCC_NANO__
#include "../constant_arithmetic.h"
#endif

static volatile u16 builtin_u16 = 1000;
static volatile s16 builtin_s16 = -1000;
static volatile u16 builtin_shift_u16 = 4;
static volatile u32 builtin_u32 = 0x12345678ul;
static volatile s32 builtin_s32 = -100000l;
static volatile u64 builtin_u64 = 0x123456789abcdef0ull;
static volatile s64 builtin_s64 = -100000ll;
static volatile u32 builtin_shift_u32 = 0x80010001ul;
static volatile u64 builtin_shift_u64 = 0x8001000200040001ull;
static volatile u16 native_rotation_inputs[] = {0x1234u, 0x8123u};

static __attribute__((noinline)) u16 native_rotate_left16(u16 value, u16 count)
{
    return __builtin_rotateleft16(value, count);
}

static __attribute__((noinline)) u16 native_rotate_right16(u16 value, u16 count)
{
    return __builtin_rotateright16(value, count);
}

static __attribute__((noinline)) u16 native_rotate_left_add16(
    u16 value, u16 count, u16 accumulator)
{
    return (u16)((accumulator + (value << count)) + (value >> (16u - count)));
}

static __attribute__((noinline)) u16 native_rotate_right_add16(
    u16 value, u16 count, u16 accumulator)
{
    return (u16)((accumulator + (value >> count)) + (value << (16u - count)));
}

static __attribute__((noinline)) int check_native_rotation16(u16 value)
{
    u16 left = value, right = value;
    u16 accumulator = value ^ 0xa55au;
    for (u16 count = 0; count < 18; ++count)
    {
        if (native_rotate_left16(value, count) != left ||
            native_rotate_right16(value, count) != right ||
            (count == 15 &&
             (native_rotate_left16(value, 0xffffu) != left ||
              native_rotate_right16(value, 0xffffu) != right)))
            return 0;
        if (count > 0 && count < 16 &&
            (native_rotate_left_add16(value, count, accumulator) !=
                 (u16)(accumulator + left) ||
             native_rotate_right_add16(value, count, accumulator) !=
                 (u16)(accumulator + right)))
            return 0;

        /* Volatile carry bits keep the one-bit reference independent. */
        volatile u16 high_bit = left & 0x8000u;
        volatile u16 low_bit = right & 1u;
        left = (u16)(left + left);
        if (high_bit)
            left |= 1u;
        right = (u16)(right >> 1);
        if (low_bit)
            right |= 0x8000u;
    }
    return 1;
}

// Cover zero divisors, top-bit divisors and every useful quotient width.
static const u16 native_division_cases[][4] =
{
    {0x0000u, 0x0000u, 0x0000u, 0x0000u},
    {0x0001u, 0x0000u, 0x0000u, 0x0001u},
    {0xffffu, 0x0000u, 0x0000u, 0xffffu},
    {0x0000u, 0x0001u, 0x0000u, 0x0000u},
    {0x0009u, 0x0007u, 0x0001u, 0x0002u},
    {0x0007u, 0x0009u, 0x0000u, 0x0007u},
    {0xffffu, 0x8001u, 0x0001u, 0x7ffeu},
    {0x8000u, 0xffffu, 0x0000u, 0x8000u},
    {0x8000u, 0x0003u, 0x2aaau, 0x0002u},
    {0xffffu, 0x0025u, 0x06ebu, 0x0008u},
    {0xffffu, 0x0001u, 0xffffu, 0x0000u},
    {0xffffu, 0x0002u, 0x7fffu, 0x0001u},
    {0xffffu, 0x0004u, 0x3fffu, 0x0003u},
    {0xffffu, 0x0008u, 0x1fffu, 0x0007u},
    {0xffffu, 0x0010u, 0x0fffu, 0x000fu},
    {0xffffu, 0x0020u, 0x07ffu, 0x001fu},
    {0xffffu, 0x0040u, 0x03ffu, 0x003fu},
    {0xffffu, 0x0080u, 0x01ffu, 0x007fu},
    {0xffffu, 0x0100u, 0x00ffu, 0x00ffu},
    {0xffffu, 0x0200u, 0x007fu, 0x01ffu},
    {0xffffu, 0x0400u, 0x003fu, 0x03ffu},
    {0xffffu, 0x0800u, 0x001fu, 0x07ffu},
    {0xffffu, 0x1000u, 0x000fu, 0x0fffu},
    {0xffffu, 0x2000u, 0x0007u, 0x1fffu},
    {0xffffu, 0x4000u, 0x0003u, 0x3fffu},
    {0xffffu, 0x8000u, 0x0001u, 0x7fffu},
};

/* Defined native signed pairs; INT_MIN/-1 is tested only through the helper
 * ABI below because that expression is undefined in C. */
static const s16 native_signed_division_cases[][4] =
{
    {9, -7, -1, 2},
    {-9, 7, -1, -2},
    {-9, -7, 1, -2},
    {(s16)0x8000u, 1, (s16)0x8000u, 0},
    {(s16)0x8000u, 2, (s16)0xc000u, 0},
    {0x7fffu, -2, (s16)0xc001u, 1},
    {-1, 0x7fffu, 0, -1},
};

static __attribute__((noinline)) void native_unsigned_division_pair(
    u16 numerator, u16 denominator, u16 *quotient, u16 *remainder)
{
    *quotient = numerator / denominator;
    *remainder = numerator % denominator;
}

static __attribute__((noinline)) void native_signed_division_pair(
    s16 numerator, s16 denominator, s16 *quotient, s16 *remainder)
{
    *quotient = numerator / denominator;
    *remainder = numerator % denominator;
}

static u16 check_native_division(void)
{
    u16 i;
    for (i = 0; i < sizeof(native_division_cases) /
                    sizeof(native_division_cases[0]); ++i)
    {
        const u16 *c = native_division_cases[i];
        u16 remainder;
        u16 native_quotient, native_remainder;
        u32 pair = __riscc_udivmodhi(c[0], c[1]);

        if ((u16)pair != c[2] || (u16)(pair >> 16) != c[3])
            return 0;
        if (c[1] != 0)
        {
            native_unsigned_division_pair(c[0], c[1],
                                          &native_quotient, &native_remainder);
            if (native_quotient != c[2] || native_remainder != c[3])
                return 0;
        }
        if (__udivhi3(c[0], c[1]) != c[2] ||
            __umodhi3(c[0], c[1]) != c[3] ||
            __udivmodhi4(c[0], c[1], &remainder) != c[2] ||
            remainder != c[3] ||
            __udivmodhi4(c[0], c[1], (u16 *)0) != c[2])
            return 0;
    }
    for (i = 0; i < sizeof(native_signed_division_cases) /
                    sizeof(native_signed_division_cases[0]); ++i)
    {
        const s16 *c = native_signed_division_cases[i];
        s16 native_quotient, native_remainder;
        u32 pair = __riscc_divmodhi(c[0], c[1]);

        native_signed_division_pair(c[0], c[1],
                                    &native_quotient, &native_remainder);
        if (native_quotient != c[2] || native_remainder != c[3] ||
            (s16)pair != c[2] || (s16)(pair >> 16) != c[3])
            return 0;
    }
    {
        u32 pair = __riscc_divmodhi(1, 0);
        if ((s16)pair != 0 || (s16)(pair >> 16) != 1)
            return 0;
        pair = __riscc_divmodhi(-1, 0);
        if ((s16)pair != 0 || (s16)(pair >> 16) != -1)
            return 0;
        pair = __riscc_divmodhi((s16)0x8000u, -1);
        if ((s16)pair != (s16)0x8000u || (s16)(pair >> 16) != 0)
            return 0;
    }
    return __divhi3(9, -7) == -1 && __modhi3(9, -7) == 2 &&
           __divhi3(-9, -7) == 1 && __modhi3(-9, -7) == -2 &&
           __divhi3((s16)0x8000u, -1) == (s16)0x8000u &&
           __modhi3((s16)0x8000u, -1) == 0;
}

u16 feature_test_builtins(void)
{
    u16 remainder16;
    s16 signed_remainder16;
    u32 remainder32;
    s32 signed_remainder32;
    u64 remainder64;
    s64 signed_remainder64;
    u16 value16 = builtin_u16;
    s16 signed16 = builtin_s16;
    u16 shift16 = builtin_shift_u16;
    u32 value32 = builtin_u32;
    s32 signed32 = builtin_s32;
    u64 value64 = builtin_u64;
    s64 signed64 = builtin_s64;
    u32 shift32 = builtin_shift_u32;
    u64 shift64 = builtin_shift_u64;

    for (unsigned i = 0; i < sizeof(native_rotation_inputs) /
                              sizeof(native_rotation_inputs[0]); ++i)
        if (!check_native_rotation16(native_rotation_inputs[i]))
            return 32;

    if (!check_native_division())
        return 30;
    if (__mulhi3(value16, 37) != 37000 ||
        __mulhi3(0xffffu, 0xffffu) != 1 ||
        __udivhi3(value16, 37) != 27 || __umodhi3(value16, 37) != 1 ||
        __udivhi3(0xffffu, 0x8001u) != 1 ||
        __umodhi3(0xffffu, 0x8001u) != 0x7ffeu ||
        __udivhi3(0x8000u, 0xffffu) != 0 ||
        __umodhi3(0x8000u, 0xffffu) != 0x8000u ||
        __udivhi3(0xffffu, 1) != 0xffffu ||
        __umodhi3(0xffffu, 1) != 0 ||
        __udivhi3(value16, 0) != 0 ||
        __umodhi3(value16, 0) != value16 ||
        __udivmodhi4(value16, 37, &remainder16) != 27 || remainder16 != 1)
        return 1;
    if (__divhi3(signed16, 37) != -27 || __modhi3(signed16, 37) != -1 ||
        __divmodhi4(signed16, 37, &signed_remainder16) != -27 ||
        signed_remainder16 != -1)
        return 2;
    if (__riscc_shlhi(0x8123u, shift16) != 0x1230u ||
        __riscc_lshrhi(0x8123u, shift16) != 0x0812u ||
        (u16)__riscc_ashrhi((s16)0x8123u, shift16) != 0xf812u)
        return 12;

    if (__mulsi3(value32, 37) != 0xa1907f58ul ||
        __mulsi3(0xfffffffful, 0xfffffffful) != 1 ||
        __mulsi3(0x00010001ul, 0x00010001ul) != 0x00020001ul ||
        __mulsi3(0x89abcdeful, 0x76543210ul) != 0xe5618cf0ul ||
        __mulsi3(0xffff0001ul, 0x0001fffful) != 0x0002fffful ||
        (u32)__ashlsi3((s32)value32, 4) != 0x23456780ul ||
        __lshrsi3(value32, 4) != 0x01234567ul ||
        (u32)__ashrsi3((s32)0x87654321ul, 4) != 0xf8765432ul)
        return 3;
    if ((u32)__ashlsi3((s32)shift32, 0) != 0x80010001ul ||
        (u32)__ashlsi3((s32)shift32, 1) != 0x00020002ul ||
        (u32)__ashlsi3((s32)shift32, 16) != 0x00010000ul ||
        (u32)__ashlsi3((s32)shift32, 31) != 0x80000000ul ||
        __lshrsi3(shift32, 1) != 0x40008000ul ||
        __lshrsi3(shift32, 16) != 0x00008001ul ||
        __lshrsi3(shift32, 31) != 1 ||
        (u32)__ashrsi3((s32)shift32, 1) != 0xc0008000ul ||
        (u32)__ashrsi3((s32)shift32, 16) != 0xffff8001ul ||
        (u32)__ashrsi3((s32)shift32, 31) != 0xfffffffful)
        return 10;
    if (__udivsi3(value32, 12345) != 0x60a4ul ||
        __umodsi3(value32, 12345) != 0x11f4ul ||
        __udivsi3(0xfffffffful, 0x80000001ul) != 1 ||
        __umodsi3(0xfffffffful, 0x80000001ul) != 0x7ffffffeul ||
        __udivsi3(0x80000000ul, 0xfffffffful) != 0 ||
        __umodsi3(0x80000000ul, 0xfffffffful) != 0x80000000ul ||
        __udivsi3(0xfffffffful, 1) != 0xfffffffful ||
        __umodsi3(0xfffffffful, 1) != 0 ||
        __udivsi3(value32, 0) != 0 ||
        __umodsi3(value32, 0) != value32 ||
        __udivmodsi4(value32, 12345, &remainder32) != 0x60a4ul ||
        remainder32 != 0x11f4ul ||
        __udivmodsi4(value32, 12345, (u32 *)0) != 0x60a4ul)
        return 4;
    if (__divsi3(signed32, 300) != -333l ||
        __modsi3(signed32, 300) != -100l ||
        __divmodsi4(signed32, 300, &signed_remainder32) != -333l ||
        signed_remainder32 != -100l ||
        __divsi3(100000l, -300) != -333l ||
        __modsi3(100000l, -300) != 100l ||
        __divsi3(-100000l, -300) != 333l ||
        __modsi3(-100000l, -300) != -100l ||
        __divsi3(-5l, 300) != 0 ||
        __modsi3(-5l, 300) != -5l ||
        __divsi3(signed32, 0) != 0 ||
        __modsi3(signed32, 0) != signed32 ||
        __divmodsi4(signed32, 300, (s32 *)0) != -333l ||
        __negsi2(signed32) != 100000l)
        return 5;

    if ((u64)__muldi3((s64)value64, 3) != 0x369d0369d0369cd0ull ||
        (u64)__ashldi3((s64)0x0000000100000001ull, 4) !=
        0x0000001000000010ull ||
        __lshrdi3(0x8000000000000001ull, 4) != 0x0800000000000000ull ||
        __ashrdi3(-0x100000000ll, 4) != -0x10000000ll)
        return 6;
    if ((u64)__ashldi3((s64)shift64, 0) != 0x8001000200040001ull ||
        (u64)__ashldi3((s64)shift64, 1) != 0x0002000400080002ull ||
        (u64)__ashldi3((s64)shift64, 16) != 0x0002000400010000ull ||
        (u64)__ashldi3((s64)shift64, 63) != 0x8000000000000000ull ||
        __lshrdi3(shift64, 1) != 0x4000800100020000ull ||
        __lshrdi3(shift64, 16) != 0x0000800100020004ull ||
        __lshrdi3(shift64, 63) != 1 ||
        (u64)__ashrdi3((s64)shift64, 1) != 0xc000800100020000ull ||
        (u64)__ashrdi3((s64)shift64, 16) !=
        0xffff800100020004ull ||
        (u64)__ashrdi3((s64)shift64, 63) != 0xffffffffffffffffull)
        return 11;
    if (!check_wide_runtime())
        return 31;
#ifndef __RISCC_NANO__
    {
        u16 detail = check_constant_arithmetic();
        if (detail)
            return detail;
    }
#endif
    if (__udivdi3(value64, 65537) != 0x0000123444445678ull ||
        __umoddi3(value64, 65537) != 0x8878ull ||
        __udivdi3(0xffffffffffffffffull, 0x8000000000000001ull) != 1 ||
        __umoddi3(0xffffffffffffffffull, 0x8000000000000001ull) !=
        0x7ffffffffffffffeull ||
        __udivdi3(0x8000000000000000ull, 0xffffffffffffffffull) != 0 ||
        __umoddi3(0x8000000000000000ull, 0xffffffffffffffffull) !=
        0x8000000000000000ull ||
        __udivdi3(0xffffffffffffffffull, 1) != 0xffffffffffffffffull ||
        __umoddi3(0xffffffffffffffffull, 1) != 0 ||
        __udivdi3(value64, 0) != 0 ||
        __umoddi3(value64, 0) != value64 ||
        __udivmoddi4(value64, 65537, &remainder64) !=
        0x0000123444445678ull ||
        remainder64 != 0x8878ull)
        return 7;
    if (__divdi3(signed64, 300) != -333ll ||
        __moddi3(signed64, 300) != -100ll ||
        __divmoddi4(signed64, 300, &signed_remainder64) != -333ll ||
        signed_remainder64 != -100ll || __negdi2(signed64) != 100000ll)
        return 8;

    if (__ucmpdi2(1, 2) != 0 || __ucmpdi2(2, 2) != 1 ||
        __ucmpdi2(3, 2) != 2 || __cmpdi2(-2, 1) != 0 ||
        __cmpdi2(-2, -2) != 1 || __cmpdi2(1, -2) != 2)
        return 9;

    return 0;
}
