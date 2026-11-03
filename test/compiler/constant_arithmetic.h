#ifndef RISCC_TEST_CONSTANT_ARITHMETIC_H
#define RISCC_TEST_CONSTANT_ARITHMETIC_H

/* The expected values below were computed independently with arbitrary-precision integers. */
static __attribute__((noinline)) u64 constant_widen_unsigned(u32 a, u32 b)
{
    return (u64)a * (u64)b;
}

static __attribute__((noinline)) s64 constant_widen_signed(s32 a, s32 b)
{
    return (s64)a * (s64)b;
}

static const volatile struct
{
    u32 a, b;
    u64 unsigned_product, signed_product;
} constant_widen_cases[] =
{
    {0x00000000ul, 0xfffffffful, 0x0000000000000000ull, 0x0000000000000000ull},
    {0x00000001ul, 0xfffffffful, 0x00000000ffffffffull, 0xffffffffffffffffull},
    {0xfffffffful, 0xfffffffful, 0xfffffffe00000001ull, 0x0000000000000001ull},
    {0x80000000ul, 0x00000002ul, 0x0000000100000000ull, 0xffffffff00000000ull},
    {0x80000000ul, 0x80000000ul, 0x4000000000000000ull, 0x4000000000000000ull},
    {0x7ffffffful, 0x7ffffffful, 0x3fffffff00000001ull, 0x3fffffff00000001ull},
    {0x7ffffffful, 0x80000000ul, 0x3fffffff80000000ull, 0xc000000080000000ull},
    {0xffff0000ul, 0x0000fffful, 0x0000fffe00010000ull, 0xffffffff00010000ull},
    {0x0000fffful, 0x0000fffful, 0x00000000fffe0001ull, 0x00000000fffe0001ull},
    {0x12345678ul, 0x76543210ul, 0x086a1c970b88d780ull, 0x086a1c970b88d780ull},
    {0x89abcdeful, 0x01234567ul, 0x009ca39dc94e4629ull, 0xff795e36c94e4629ull},
    {0xffff8001ul, 0x0001fffful, 0x0001fffe00027fffull, 0xffffffff00027fffull},
    {0x1b4d360dul, 0x1af5dbd1ul, 0x02e00fd363b73f9dull, 0x02e00fd363b73f9dull},
    {0xe6a38893ul, 0x70eea2aful, 0x65be8a5a6ee1627dull, 0xf4cfe7ab6ee1627dull},
    {0xe11c5428ul, 0xa3dc5f7ful, 0x9016d1e6faa897d8ull, 0x0b1e1e3ffaa897d8ull},
    {0x2c610c70ul, 0x24806b66ul, 0x0653e8e436ddc4a0ull, 0x0653e8e436ddc4a0ull},
};

#if !defined(__RISCC_NANO__)
/* Twice-native-width multiplies by small constants, modulo the result width. */
#if defined(__RISCC_RC32__)
typedef u64 constant_double_native;
typedef s64 constant_signed_double_native;
typedef u32 constant_native;
typedef s32 constant_signed_native;
#define CONSTANT_NATIVE_BITS 32u
#else
typedef u32 constant_double_native;
typedef s32 constant_signed_double_native;
typedef u16 constant_native;
typedef s16 constant_signed_native;
#define CONSTANT_NATIVE_BITS 16u
#endif

/* Native inputs widened before multiplication, including high-word-only uses. */
static __attribute__((noinline)) constant_double_native
constant_native_product_unsigned(constant_native a, constant_native b)
{
    return (constant_double_native)a * (constant_double_native)b;
}

static __attribute__((noinline)) constant_double_native
constant_native_product_signed(constant_signed_native a, constant_signed_native b)
{
    return (constant_double_native)((constant_signed_double_native)a *
                                    (constant_signed_double_native)b);
}

/* Setting bit two proves the helper's second operand cannot be 0, 1, 2 or 3. */
static __attribute__((noinline)) constant_double_native
constant_native_large_unsigned(constant_native a, constant_native b)
{
    return (constant_double_native)a * (constant_double_native)(b | 4u);
}

static __attribute__((noinline)) constant_double_native
constant_native_large_signed(constant_signed_native a, constant_native b)
{
    constant_signed_native large = (constant_signed_native)(b | 4u);
    return (constant_double_native)((constant_signed_double_native)a *
                                    (constant_signed_double_native)large);
}

#if defined(__RISCC_FULL__)
extern constant_double_native __riscc_umulwide_large(constant_native,
                                                   constant_native);
extern constant_signed_double_native __riscc_smulwide_large(
    constant_signed_native, constant_signed_native);
#endif

static __attribute__((noinline)) constant_native
constant_native_high_unsigned(constant_native a, constant_native b)
{
    return (constant_native)(((constant_double_native)a *
                              (constant_double_native)b) >> CONSTANT_NATIVE_BITS);
}

static __attribute__((noinline)) constant_native
constant_native_high_signed(constant_signed_native a, constant_signed_native b)
{
    constant_double_native bits = (constant_double_native)
        ((constant_signed_double_native)a * (constant_signed_double_native)b);
    return (constant_native)(bits >> CONSTANT_NATIVE_BITS);
}

static __attribute__((noinline)) constant_double_native
constant_native_square_unsigned(constant_native a)
{
    return (constant_double_native)a * (constant_double_native)a;
}

static __attribute__((noinline)) constant_double_native
constant_native_square_signed(constant_signed_native a)
{
    return (constant_double_native)((constant_signed_double_native)a *
                                    (constant_signed_double_native)a);
}

static __attribute__((noinline)) constant_native
constant_native_square_high_unsigned(constant_native a)
{
    return (constant_native)(((constant_double_native)a *
                              (constant_double_native)a) >> CONSTANT_NATIVE_BITS);
}

static __attribute__((noinline)) constant_native
constant_native_square_high_signed(constant_signed_native a)
{
    constant_double_native bits = (constant_double_native)
        ((constant_signed_double_native)a * (constant_signed_double_native)a);
    return (constant_native)(bits >> CONSTANT_NATIVE_BITS);
}

#undef CONSTANT_NATIVE_BITS

/* Native-width constant quotient/remainder cases.  The expected values in
 * the tables below are host-generated literals; do not derive them with a
 * target division expression.  Keeping quotient and remainder live in the
 * same noinline function also exercises paired lowering rather than two
 * unrelated operations. */
typedef constant_native (*constant_native_unsigned_divrem_fn)(
    constant_native, constant_native *);
typedef constant_signed_native (*constant_native_signed_divrem_fn)(
    constant_signed_native, constant_signed_native *);

#define DEFINE_NATIVE_UNSIGNED_DIVREM(name, divisor)                         \
  static __attribute__((noinline)) constant_native                         \
      constant_native_unsigned_divrem_##name(constant_native value,         \
                                             constant_native *remainder) {   \
    *remainder = value % (constant_native)(divisor);                         \
    return value / (constant_native)(divisor);                               \
  }

#define DEFINE_NATIVE_SIGNED_DIVREM(name, divisor)                           \
  static __attribute__((noinline)) constant_signed_native                   \
      constant_native_signed_divrem_##name(constant_signed_native value,     \
                                           constant_signed_native *remainder) { \
    *remainder = value % (constant_signed_native)(divisor);                  \
    return value / (constant_signed_native)(divisor);                        \
  }

DEFINE_NATIVE_UNSIGNED_DIVREM(u3, 3)
DEFINE_NATIVE_UNSIGNED_DIVREM(u7, 7)
DEFINE_NATIVE_UNSIGNED_DIVREM(u10, 10)
DEFINE_NATIVE_UNSIGNED_DIVREM(u26, 26)
DEFINE_NATIVE_UNSIGNED_DIVREM(u65521, 65521)

DEFINE_NATIVE_SIGNED_DIVREM(s3, 3)
DEFINE_NATIVE_SIGNED_DIVREM(s7, 7)
DEFINE_NATIVE_SIGNED_DIVREM(s26, 26)
DEFINE_NATIVE_SIGNED_DIVREM(sn7, -7)

#undef DEFINE_NATIVE_UNSIGNED_DIVREM
#undef DEFINE_NATIVE_SIGNED_DIVREM

typedef struct {
  constant_native_unsigned_divrem_fn function;
  constant_native input;
  constant_native expected_quotient;
  constant_native expected_remainder;
} constant_native_unsigned_divrem_case;

typedef struct {
  constant_native_signed_divrem_fn function;
  constant_native input;
  constant_native expected_quotient;
  constant_native expected_remainder;
} constant_native_signed_divrem_case;

#if defined(__RISCC_RC32__)
static const volatile constant_native_unsigned_divrem_case
    constant_native_unsigned_divrem_cases[] = {
        {constant_native_unsigned_divrem_u3, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_unsigned_divrem_u3, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_unsigned_divrem_u3, 0x00000002u, 0x00000000u,
         0x00000002u},
        {constant_native_unsigned_divrem_u3, 0x00000003u, 0x00000001u,
         0x00000000u},
        {constant_native_unsigned_divrem_u3, 0x00000004u, 0x00000001u,
         0x00000001u},
        {constant_native_unsigned_divrem_u3, 0x80000000u, 0x2aaaaaaau,
         0x00000002u},
        {constant_native_unsigned_divrem_u3, 0x12345678u, 0x06117228u,
         0x00000000u},
        {constant_native_unsigned_divrem_u3, 0xffffffffu, 0x55555555u,
         0x00000000u},
        {constant_native_unsigned_divrem_u7, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_unsigned_divrem_u7, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_unsigned_divrem_u7, 0x00000006u, 0x00000000u,
         0x00000006u},
        {constant_native_unsigned_divrem_u7, 0x00000007u, 0x00000001u,
         0x00000000u},
        {constant_native_unsigned_divrem_u7, 0x00000008u, 0x00000001u,
         0x00000001u},
        {constant_native_unsigned_divrem_u7, 0x80000000u, 0x12492492u,
         0x00000002u},
        {constant_native_unsigned_divrem_u7, 0x12345678u, 0x0299c335u,
         0x00000005u},
        {constant_native_unsigned_divrem_u7, 0xffffffffu, 0x24924924u,
         0x00000003u},
        {constant_native_unsigned_divrem_u10, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_unsigned_divrem_u10, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_unsigned_divrem_u10, 0x00000009u, 0x00000000u,
         0x00000009u},
        {constant_native_unsigned_divrem_u10, 0x0000000au, 0x00000001u,
         0x00000000u},
        {constant_native_unsigned_divrem_u10, 0x0000000bu, 0x00000001u,
         0x00000001u},
        {constant_native_unsigned_divrem_u10, 0x80000000u, 0x0cccccccu,
         0x00000008u},
        {constant_native_unsigned_divrem_u10, 0x12345678u, 0x01d208a5u,
         0x00000006u},
        {constant_native_unsigned_divrem_u10, 0xffffffffu, 0x19999999u,
         0x00000005u},
        {constant_native_unsigned_divrem_u26, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_unsigned_divrem_u26, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_unsigned_divrem_u26, 0x00000019u, 0x00000000u,
         0x00000019u},
        {constant_native_unsigned_divrem_u26, 0x0000001au, 0x00000001u,
         0x00000000u},
        {constant_native_unsigned_divrem_u26, 0x0000001bu, 0x00000001u,
         0x00000001u},
        {constant_native_unsigned_divrem_u26, 0x80000000u, 0x04ec4ec4u,
         0x00000018u},
        {constant_native_unsigned_divrem_u26, 0x12345678u, 0x00b33e67u,
         0x00000002u},
        {constant_native_unsigned_divrem_u26, 0xffffffffu, 0x09d89d89u,
         0x00000015u},
        {constant_native_unsigned_divrem_u65521, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_unsigned_divrem_u65521, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_unsigned_divrem_u65521, 0x0000fff0u, 0x00000000u,
         0x0000fff0u},
        {constant_native_unsigned_divrem_u65521, 0x0000fff1u, 0x00000001u,
         0x00000000u},
        {constant_native_unsigned_divrem_u65521, 0x0000fff2u, 0x00000001u,
         0x00000001u},
        {constant_native_unsigned_divrem_u65521, 0x80000000u, 0x00008007u,
         0x00008069u},
        {constant_native_unsigned_divrem_u65521, 0x12345678u, 0x00001235u,
         0x00006793u},
        {constant_native_unsigned_divrem_u65521, 0xffffffffu, 0x0001000fu,
         0x000000e0u},
};

static const volatile constant_native_signed_divrem_case
    constant_native_signed_divrem_cases[] = {
        {constant_native_signed_divrem_s3, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_signed_divrem_s3, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_signed_divrem_s3, 0xffffffffu, 0x00000000u,
         0xffffffffu},
        {constant_native_signed_divrem_s3, 0x00000003u, 0x00000001u,
         0x00000000u},
        {constant_native_signed_divrem_s3, 0xfffffffdu, 0xffffffffu,
         0x00000000u},
        {constant_native_signed_divrem_s3, 0x80000000u, 0xd5555556u,
         0xfffffffeu},
        {constant_native_signed_divrem_s3, 0x7fffffffu, 0x2aaaaaaau,
         0x00000001u},
        {constant_native_signed_divrem_s3, 0xff439eb2u, 0xffc134e6u,
         0x00000000u},
        {constant_native_signed_divrem_s3, 0x00bc614eu, 0x003ecb1au,
         0x00000000u},
        {constant_native_signed_divrem_s7, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_signed_divrem_s7, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_signed_divrem_s7, 0xffffffffu, 0x00000000u,
         0xffffffffu},
        {constant_native_signed_divrem_s7, 0x00000007u, 0x00000001u,
         0x00000000u},
        {constant_native_signed_divrem_s7, 0xfffffff9u, 0xffffffffu,
         0x00000000u},
        {constant_native_signed_divrem_s7, 0x80000000u, 0xedb6db6eu,
         0xfffffffeu},
        {constant_native_signed_divrem_s7, 0x7fffffffu, 0x12492492u,
         0x00000001u},
        {constant_native_signed_divrem_s7, 0xff439eb2u, 0xffe516acu,
         0xfffffffeu},
        {constant_native_signed_divrem_s7, 0x00bc614eu, 0x001ae954u,
         0x00000002u},
        {constant_native_signed_divrem_s26, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_signed_divrem_s26, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_signed_divrem_s26, 0xffffffffu, 0x00000000u,
         0xffffffffu},
        {constant_native_signed_divrem_s26, 0x0000001au, 0x00000001u,
         0x00000000u},
        {constant_native_signed_divrem_s26, 0xffffffe6u, 0xffffffffu,
         0x00000000u},
        {constant_native_signed_divrem_s26, 0x80000000u, 0xfb13b13cu,
         0xffffffe8u},
        {constant_native_signed_divrem_s26, 0x7fffffffu, 0x04ec4ec4u,
         0x00000017u},
        {constant_native_signed_divrem_s26, 0xff439eb2u, 0xfff8c12fu,
         0xffffffecu},
        {constant_native_signed_divrem_s26, 0x00bc614eu, 0x00073ed1u,
         0x00000014u},
        {constant_native_signed_divrem_sn7, 0x00000000u, 0x00000000u,
         0x00000000u},
        {constant_native_signed_divrem_sn7, 0x00000001u, 0x00000000u,
         0x00000001u},
        {constant_native_signed_divrem_sn7, 0xffffffffu, 0x00000000u,
         0xffffffffu},
        {constant_native_signed_divrem_sn7, 0xfffffff9u, 0x00000001u,
         0x00000000u},
        {constant_native_signed_divrem_sn7, 0x00000007u, 0xffffffffu,
         0x00000000u},
        {constant_native_signed_divrem_sn7, 0x80000000u, 0x12492492u,
         0xfffffffeu},
        {constant_native_signed_divrem_sn7, 0x7fffffffu, 0xedb6db6eu,
         0x00000001u},
        {constant_native_signed_divrem_sn7, 0xff439eb2u, 0x001ae954u,
         0xfffffffeu},
        {constant_native_signed_divrem_sn7, 0x00bc614eu, 0xffe516acu,
         0x00000002u},
};
#else
static const volatile constant_native_unsigned_divrem_case
    constant_native_unsigned_divrem_cases[] = {
        {constant_native_unsigned_divrem_u3, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_unsigned_divrem_u3, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_unsigned_divrem_u3, 0x0002u, 0x0000u, 0x0002u},
        {constant_native_unsigned_divrem_u3, 0x0003u, 0x0001u, 0x0000u},
        {constant_native_unsigned_divrem_u3, 0x0004u, 0x0001u, 0x0001u},
        {constant_native_unsigned_divrem_u3, 0x8000u, 0x2aaau, 0x0002u},
        {constant_native_unsigned_divrem_u3, 0x1234u, 0x0611u, 0x0001u},
        {constant_native_unsigned_divrem_u3, 0xffffu, 0x5555u, 0x0000u},
        {constant_native_unsigned_divrem_u7, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_unsigned_divrem_u7, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_unsigned_divrem_u7, 0x0006u, 0x0000u, 0x0006u},
        {constant_native_unsigned_divrem_u7, 0x0007u, 0x0001u, 0x0000u},
        {constant_native_unsigned_divrem_u7, 0x0008u, 0x0001u, 0x0001u},
        {constant_native_unsigned_divrem_u7, 0x8000u, 0x1249u, 0x0001u},
        {constant_native_unsigned_divrem_u7, 0x1234u, 0x0299u, 0x0005u},
        {constant_native_unsigned_divrem_u7, 0xffffu, 0x2492u, 0x0001u},
        {constant_native_unsigned_divrem_u10, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_unsigned_divrem_u10, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_unsigned_divrem_u10, 0x0009u, 0x0000u, 0x0009u},
        {constant_native_unsigned_divrem_u10, 0x000au, 0x0001u, 0x0000u},
        {constant_native_unsigned_divrem_u10, 0x000bu, 0x0001u, 0x0001u},
        {constant_native_unsigned_divrem_u10, 0x8000u, 0x0cccu, 0x0008u},
        {constant_native_unsigned_divrem_u10, 0x1234u, 0x01d2u, 0x0000u},
        {constant_native_unsigned_divrem_u10, 0xffffu, 0x1999u, 0x0005u},
        {constant_native_unsigned_divrem_u26, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_unsigned_divrem_u26, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_unsigned_divrem_u26, 0x0019u, 0x0000u, 0x0019u},
        {constant_native_unsigned_divrem_u26, 0x001au, 0x0001u, 0x0000u},
        {constant_native_unsigned_divrem_u26, 0x001bu, 0x0001u, 0x0001u},
        {constant_native_unsigned_divrem_u26, 0x8000u, 0x04ecu, 0x0008u},
        {constant_native_unsigned_divrem_u26, 0x1234u, 0x00b3u, 0x0006u},
        {constant_native_unsigned_divrem_u26, 0xffffu, 0x09d8u, 0x000fu},
        {constant_native_unsigned_divrem_u65521, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_unsigned_divrem_u65521, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_unsigned_divrem_u65521, 0xfff0u, 0x0000u, 0xfff0u},
        {constant_native_unsigned_divrem_u65521, 0xfff1u, 0x0001u, 0x0000u},
        {constant_native_unsigned_divrem_u65521, 0xfff2u, 0x0001u, 0x0001u},
        {constant_native_unsigned_divrem_u65521, 0x8000u, 0x0000u, 0x8000u},
        {constant_native_unsigned_divrem_u65521, 0x1234u, 0x0000u, 0x1234u},
        {constant_native_unsigned_divrem_u65521, 0xffffu, 0x0001u, 0x000eu},
};

static const volatile constant_native_signed_divrem_case
    constant_native_signed_divrem_cases[] = {
        {constant_native_signed_divrem_s3, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_signed_divrem_s3, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_signed_divrem_s3, 0xffffu, 0x0000u, 0xffffu},
        {constant_native_signed_divrem_s3, 0x0003u, 0x0001u, 0x0000u},
        {constant_native_signed_divrem_s3, 0xfffdu, 0xffffu, 0x0000u},
        {constant_native_signed_divrem_s3, 0x8000u, 0xd556u, 0xfffeu},
        {constant_native_signed_divrem_s3, 0x7fffu, 0x2aaau, 0x0001u},
        {constant_native_signed_divrem_s3, 0xfb2eu, 0xfe65u, 0xffffu},
        {constant_native_signed_divrem_s3, 0x04d2u, 0x019bu, 0x0001u},
        {constant_native_signed_divrem_s7, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_signed_divrem_s7, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_signed_divrem_s7, 0xffffu, 0x0000u, 0xffffu},
        {constant_native_signed_divrem_s7, 0x0007u, 0x0001u, 0x0000u},
        {constant_native_signed_divrem_s7, 0xfff9u, 0xffffu, 0x0000u},
        {constant_native_signed_divrem_s7, 0x8000u, 0xedb7u, 0xffffu},
        {constant_native_signed_divrem_s7, 0x7fffu, 0x1249u, 0x0000u},
        {constant_native_signed_divrem_s7, 0xfb2eu, 0xff50u, 0xfffeu},
        {constant_native_signed_divrem_s7, 0x04d2u, 0x00b0u, 0x0002u},
        {constant_native_signed_divrem_s26, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_signed_divrem_s26, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_signed_divrem_s26, 0xffffu, 0x0000u, 0xffffu},
        {constant_native_signed_divrem_s26, 0x001au, 0x0001u, 0x0000u},
        {constant_native_signed_divrem_s26, 0xffe6u, 0xffffu, 0x0000u},
        {constant_native_signed_divrem_s26, 0x8000u, 0xfb14u, 0xfff8u},
        {constant_native_signed_divrem_s26, 0x7fffu, 0x04ecu, 0x0007u},
        {constant_native_signed_divrem_s26, 0xfb2eu, 0xffd1u, 0xfff4u},
        {constant_native_signed_divrem_s26, 0x04d2u, 0x002fu, 0x000cu},
        {constant_native_signed_divrem_sn7, 0x0000u, 0x0000u, 0x0000u},
        {constant_native_signed_divrem_sn7, 0x0001u, 0x0000u, 0x0001u},
        {constant_native_signed_divrem_sn7, 0xffffu, 0x0000u, 0xffffu},
        {constant_native_signed_divrem_sn7, 0xfff9u, 0x0001u, 0x0000u},
        {constant_native_signed_divrem_sn7, 0x0007u, 0xffffu, 0x0000u},
        {constant_native_signed_divrem_sn7, 0x8000u, 0x1249u, 0xffffu},
        {constant_native_signed_divrem_sn7, 0x7fffu, 0xedb7u, 0x0000u},
        {constant_native_signed_divrem_sn7, 0xfb2eu, 0x00b0u, 0xfffeu},
        {constant_native_signed_divrem_sn7, 0x04d2u, 0xff50u, 0x0002u},
};
#endif

/* Independent full and upper-half constants; inputs are native bit patterns. */
static const volatile struct
{
    constant_native a, b;
    constant_double_native unsigned_full, signed_full;
    constant_native unsigned_high, signed_high;
} constant_native_product_cases[] =
{
#if defined(__RISCC_RC32__)
    {0x00000000u, 0x00000000u, 0x0000000000000000ull, 0x0000000000000000ull, 0x00000000u, 0x00000000u},
    {0x00000000u, 0x00000004u, 0x0000000000000000ull, 0x0000000000000000ull, 0x00000000u, 0x00000000u},
    {0x80000000u, 0x00000004u, 0x0000000200000000ull, 0xfffffffe00000000ull, 0x00000002u, 0xfffffffeu},
    {0x00000000u, 0xffffffffu, 0x0000000000000000ull, 0x0000000000000000ull, 0x00000000u, 0x00000000u},
    {0x00000001u, 0xffffffffu, 0x00000000ffffffffull, 0xffffffffffffffffull, 0x00000000u, 0xffffffffu},
    {0xffffffffu, 0xffffffffu, 0xfffffffe00000001ull, 0x0000000000000001ull, 0xfffffffeu, 0x00000000u},
    {0x80000000u, 0x00000001u, 0x0000000080000000ull, 0xffffffff80000000ull, 0x00000000u, 0xffffffffu},
    {0x00000002u, 0x80000000u, 0x0000000100000000ull, 0xffffffff00000000ull, 0x00000001u, 0xffffffffu},
    {0x00000003u, 0x80000000u, 0x0000000180000000ull, 0xfffffffe80000000ull, 0x00000001u, 0xfffffffeu},
    {0x00000003u, 0xffffffffu, 0x00000002fffffffdull, 0xfffffffffffffffdull, 0x00000002u, 0xffffffffu},
    {0x80000000u, 0xffffffffu, 0x7fffffff80000000ull, 0x0000000080000000ull, 0x7fffffffu, 0x00000000u},
    {0x80000000u, 0x80000000u, 0x4000000000000000ull, 0x4000000000000000ull, 0x40000000u, 0x40000000u},
    {0x7fffffffu, 0x7fffffffu, 0x3fffffff00000001ull, 0x3fffffff00000001ull, 0x3fffffffu, 0x3fffffffu},
    {0x7fffffffu, 0x80000000u, 0x3fffffff80000000ull, 0xc000000080000000ull, 0x3fffffffu, 0xc0000000u},
    {0x00000003u, 0x00000007u, 0x0000000000000015ull, 0x0000000000000015ull, 0x00000000u, 0x00000000u},
    {0xffff0000u, 0x0000ffffu, 0x0000fffe00010000ull, 0xffffffff00010000ull, 0x0000fffeu, 0xffffffffu},
    {0x49a27511u, 0xacb857b1u, 0x31ae2ca4af53b7c1ull, 0xe80bb793af53b7c1ull, 0x31ae2ca4u, 0xe80bb793u},
    {0xb36ba2eeu, 0xaa1bede3u, 0x77390d45f961cf0aull, 0x19b17c74f961cf0aull, 0x77390d45u, 0x19b17c74u},
    {0x00000001u, 0x00000001u, 0x0000000000000001ull, 0x0000000000000001ull, 0x00000000u, 0x00000000u},
    {0x00000002u, 0x00000002u, 0x0000000000000004ull, 0x0000000000000004ull, 0x00000000u, 0x00000000u},
    {0x00000003u, 0x00000003u, 0x0000000000000009ull, 0x0000000000000009ull, 0x00000000u, 0x00000000u},
    {0x0000ffffu, 0x0000ffffu, 0x00000000fffe0001ull, 0x00000000fffe0001ull, 0x00000000u, 0x00000000u},
    {0x00010001u, 0x00010001u, 0x0000000100020001ull, 0x0000000100020001ull, 0x00000001u, 0x00000001u},
    {0x8000ffffu, 0x8000ffffu, 0x4000fffffffe0001ull, 0x3fff0001fffe0001ull, 0x4000ffffu, 0x3fff0001u},
    {0x5aa5a55au, 0x5aa5a55au, 0x2018e371d8d123a4ull, 0x2018e371d8d123a4ull, 0x2018e371u, 0x2018e371u},
#else
    {0x0000u, 0x0000u, 0x00000000ul, 0x00000000ul, 0x0000u, 0x0000u},
    {0x0000u, 0x0004u, 0x00000000ul, 0x00000000ul, 0x0000u, 0x0000u},
    {0x8000u, 0x0004u, 0x00020000ul, 0xfffe0000ul, 0x0002u, 0xfffeu},
    {0x0000u, 0xffffu, 0x00000000ul, 0x00000000ul, 0x0000u, 0x0000u},
    {0x0001u, 0xffffu, 0x0000fffful, 0xfffffffful, 0x0000u, 0xffffu},
    {0xffffu, 0xffffu, 0xfffe0001ul, 0x00000001ul, 0xfffeu, 0x0000u},
    {0x8000u, 0x0001u, 0x00008000ul, 0xffff8000ul, 0x0000u, 0xffffu},
    {0x0002u, 0x8000u, 0x00010000ul, 0xffff0000ul, 0x0001u, 0xffffu},
    {0x0003u, 0x8000u, 0x00018000ul, 0xfffe8000ul, 0x0001u, 0xfffeu},
    {0x0003u, 0xffffu, 0x0002fffdul, 0xfffffffdul, 0x0002u, 0xffffu},
    {0x8000u, 0xffffu, 0x7fff8000ul, 0x00008000ul, 0x7fffu, 0x0000u},
    {0x8000u, 0x8000u, 0x40000000ul, 0x40000000ul, 0x4000u, 0x4000u},
    {0x7fffu, 0x7fffu, 0x3fff0001ul, 0x3fff0001ul, 0x3fffu, 0x3fffu},
    {0x7fffu, 0x8000u, 0x3fff8000ul, 0xc0008000ul, 0x3fffu, 0xc000u},
    {0x0003u, 0x0007u, 0x00000015ul, 0x00000015ul, 0x0000u, 0x0000u},
    {0xff00u, 0x00ffu, 0x00fe0100ul, 0xffff0100ul, 0x00feu, 0xffffu},
    {0xc14cu, 0xff9bu, 0xc0ffbd04ul, 0x0018bd04ul, 0xc0ffu, 0x0018u},
    {0x8952u, 0x19b8u, 0x0dcbb4f0ul, 0xf413b4f0ul, 0x0dcbu, 0xf413u},
    {0x0001u, 0x0001u, 0x00000001ul, 0x00000001ul, 0x0000u, 0x0000u},
    {0x0002u, 0x0002u, 0x00000004ul, 0x00000004ul, 0x0000u, 0x0000u},
    {0x0003u, 0x0003u, 0x00000009ul, 0x00000009ul, 0x0000u, 0x0000u},
    {0x00ffu, 0x00ffu, 0x0000fe01ul, 0x0000fe01ul, 0x0000u, 0x0000u},
    {0x0101u, 0x0101u, 0x00010201ul, 0x00010201ul, 0x0001u, 0x0001u},
    {0x80ffu, 0x80ffu, 0x40fffe01ul, 0x3f01fe01ul, 0x40ffu, 0x3f01u},
    {0x5aa5u, 0x5aa5u, 0x20186e59ul, 0x20186e59ul, 0x2018u, 0x2018u},
#endif
};

#define DEFINE_SMALL_CONSTANT_MULTIPLY(name, multiplier) \
    static __attribute__((noinline)) constant_double_native \
    constant_multiply_##name(constant_double_native value) \
    { return value * (constant_double_native)(multiplier); }

DEFINE_SMALL_CONSTANT_MULTIPLY(p3, 3)
DEFINE_SMALL_CONSTANT_MULTIPLY(p5, 5)
DEFINE_SMALL_CONSTANT_MULTIPLY(p7, 7)
DEFINE_SMALL_CONSTANT_MULTIPLY(n3, -3)
DEFINE_SMALL_CONSTANT_MULTIPLY(n5, -5)
DEFINE_SMALL_CONSTANT_MULTIPLY(n7, -7)

#define CONSTANT_WORD_POWER ((constant_double_native)1 << __RISCC_XLEN__)
DEFINE_SMALL_CONSTANT_MULTIPLY(word_minus, CONSTANT_WORD_POWER - 1)
DEFINE_SMALL_CONSTANT_MULTIPLY(word_plus, CONSTANT_WORD_POWER + 1)
DEFINE_SMALL_CONSTANT_MULTIPLY(negative_word_minus, 1 - CONSTANT_WORD_POWER)
DEFINE_SMALL_CONSTANT_MULTIPLY(negative_word_plus, 0 - (CONSTANT_WORD_POWER + 1))
#undef CONSTANT_WORD_POWER

#undef DEFINE_SMALL_CONSTANT_MULTIPLY

static constant_double_native (*const constant_multipliers[])(constant_double_native) =
{
    constant_multiply_p3, constant_multiply_p5, constant_multiply_p7,
    constant_multiply_n3, constant_multiply_n5, constant_multiply_n7,
    constant_multiply_word_minus, constant_multiply_word_plus,
    constant_multiply_negative_word_minus, constant_multiply_negative_word_plus,
};

static const volatile struct
{
    constant_double_native input;
    constant_double_native expected[10];
} constant_small_multiply_cases[] =
{
#if defined(__RISCC_RC32__)
    {0x0000000000000000ull,
     {0x0000000000000000ull, 0x0000000000000000ull, 0x0000000000000000ull,
      0x0000000000000000ull, 0x0000000000000000ull, 0x0000000000000000ull,
      0x0000000000000000ull, 0x0000000000000000ull,
      0x0000000000000000ull, 0x0000000000000000ull}},
    {0x0000000000000001ull,
     {0x0000000000000003ull, 0x0000000000000005ull, 0x0000000000000007ull,
      0xfffffffffffffffdull, 0xfffffffffffffffbull, 0xfffffffffffffff9ull,
      0x00000000ffffffffull, 0x0000000100000001ull,
      0xffffffff00000001ull, 0xfffffffeffffffffull}},
    {0x8000000000000001ull,
     {0x8000000000000003ull, 0x8000000000000005ull, 0x8000000000000007ull,
      0x7ffffffffffffffdull, 0x7ffffffffffffffbull, 0x7ffffffffffffff9ull,
      0x80000000ffffffffull, 0x8000000100000001ull,
      0x7fffffff00000001ull, 0x7ffffffeffffffffull}},
    {0xffffffffffffffffull,
     {0xfffffffffffffffdull, 0xfffffffffffffffbull, 0xfffffffffffffff9ull,
      0x0000000000000003ull, 0x0000000000000005ull, 0x0000000000000007ull,
      0xffffffff00000001ull, 0xfffffffeffffffffull,
      0x00000000ffffffffull, 0x0000000100000001ull}},
    {0x00000001ffffffffull,
     {0x00000005fffffffdull, 0x00000009fffffffbull, 0x0000000dfffffff9ull,
      0xfffffffa00000003ull, 0xfffffff600000005ull, 0xfffffff200000007ull,
      0xfffffffd00000001ull, 0x00000000ffffffffull,
      0x00000002ffffffffull, 0xffffffff00000001ull}},
    {0x123456789abcdef0ull,
     {0x369d0369d0369cd0ull, 0x5b05b05b05b05ab0ull, 0x7f6e5d4c3b2a1890ull,
      0xc962fc962fc96330ull, 0xa4fa4fa4fa4fa550ull, 0x8091a2b3c4d5e770ull,
      0x8888887765432110ull, 0xacf135689abcdef0ull,
      0x777777889abcdef0ull, 0x530eca9765432110ull}},
    {0xa55ac33c89abcdefull,
     {0xf01049b59d0369cdull, 0x3ac5d02eb05b05abull, 0x857b56a7c3b2a189ull,
      0x0fefb64a62fc9633ull, 0xc53a2fd14fa4fa55ull, 0x7a84a9583c4d5e77ull,
      0xe4510ab276543211ull, 0x2f06912b89abcdefull,
      0x1baef54d89abcdefull, 0xd0f96ed476543211ull}},
#else
    {0x00000000ul,
     {0x00000000ul, 0x00000000ul, 0x00000000ul,
      0x00000000ul, 0x00000000ul, 0x00000000ul,
      0x00000000ul, 0x00000000ul,
      0x00000000ul, 0x00000000ul}},
    {0x00000001ul,
     {0x00000003ul, 0x00000005ul, 0x00000007ul,
      0xfffffffdul, 0xfffffffbul, 0xfffffff9ul,
      0x0000fffful, 0x00010001ul,
      0xffff0001ul, 0xfffefffful}},
    {0x80000001ul,
     {0x80000003ul, 0x80000005ul, 0x80000007ul,
      0x7ffffffdul, 0x7ffffffbul, 0x7ffffff9ul,
      0x8000fffful, 0x80010001ul,
      0x7fff0001ul, 0x7ffefffful}},
    {0xfffffffful,
     {0xfffffffdul, 0xfffffffbul, 0xfffffff9ul,
      0x00000003ul, 0x00000005ul, 0x00000007ul,
      0xffff0001ul, 0xfffefffful,
      0x0000fffful, 0x00010001ul}},
    {0x0001fffful,
     {0x0005fffdul, 0x0009fffbul, 0x000dfff9ul,
      0xfffa0003ul, 0xfff60005ul, 0xfff20007ul,
      0xfffd0001ul, 0x0000fffful,
      0x0002fffful, 0xffff0001ul}},
    {0x12345678ul,
     {0x369d0368ul, 0x5b05b058ul, 0x7f6e5d48ul,
      0xc962fc98ul, 0xa4fa4fa8ul, 0x8091a2b8ul,
      0x4443a988ul, 0x68ac5678ul,
      0xbbbc5678ul, 0x9753a988ul}},
    {0xa55ac33cul,
     {0xf01049b4ul, 0x3ac5d02cul, 0x857b56a4ul,
      0x0fefb64cul, 0xc53a2fd4ul, 0x7a84a95cul,
      0x1de13cc4ul, 0x6896c33cul,
      0xe21ec33cul, 0x97693cc4ul}},
#endif
};
#endif

#define DEFINE_CONSTANT_UNSIGNED_DIVISION(name, divisor) \
    static __attribute__((noinline)) u32 constant_quotient_##name(u32 value) \
    { return value / (divisor); } \
    static __attribute__((noinline)) u32 constant_remainder_##name(u32 value) \
    { return value % (divisor); }

#define DEFINE_CONSTANT_SIGNED_DIVISION(name, divisor) \
    static __attribute__((noinline)) s32 constant_quotient_##name(s32 value) \
    { return value / (divisor); } \
    static __attribute__((noinline)) s32 constant_remainder_##name(s32 value) \
    { return value % (divisor); }

DEFINE_CONSTANT_UNSIGNED_DIVISION(u3, 3ul)
DEFINE_CONSTANT_UNSIGNED_DIVISION(u7, 7ul)
DEFINE_CONSTANT_UNSIGNED_DIVISION(u10, 10ul)
DEFINE_CONSTANT_UNSIGNED_DIVISION(u26, 26ul)
DEFINE_CONSTANT_UNSIGNED_DIVISION(u94, 94ul)
DEFINE_CONSTANT_UNSIGNED_DIVISION(u65537, 65537ul)
DEFINE_CONSTANT_UNSIGNED_DIVISION(u2147483649, 2147483649ul)
DEFINE_CONSTANT_UNSIGNED_DIVISION(u4294967295, 4294967295ul)
DEFINE_CONSTANT_SIGNED_DIVISION(p2, 2l)
DEFINE_CONSTANT_SIGNED_DIVISION(p4, 4l)
DEFINE_CONSTANT_SIGNED_DIVISION(p3, 3l)
DEFINE_CONSTANT_SIGNED_DIVISION(p7, 7l)
DEFINE_CONSTANT_SIGNED_DIVISION(p10, 10l)
DEFINE_CONSTANT_SIGNED_DIVISION(p26, 26l)
DEFINE_CONSTANT_SIGNED_DIVISION(p94, 94l)
DEFINE_CONSTANT_SIGNED_DIVISION(p65537, 65537l)
DEFINE_CONSTANT_SIGNED_DIVISION(p2147483647, 2147483647l)
DEFINE_CONSTANT_SIGNED_DIVISION(n3, -3l)
DEFINE_CONSTANT_SIGNED_DIVISION(n7, -7l)
DEFINE_CONSTANT_SIGNED_DIVISION(n10, -10l)
DEFINE_CONSTANT_SIGNED_DIVISION(n26, -26l)
DEFINE_CONSTANT_SIGNED_DIVISION(n94, -94l)
DEFINE_CONSTANT_SIGNED_DIVISION(n65537, -65537l)
DEFINE_CONSTANT_SIGNED_DIVISION(n2147483647, -2147483647l)
DEFINE_CONSTANT_SIGNED_DIVISION(n8, -8l)

#undef DEFINE_CONSTANT_UNSIGNED_DIVISION
#undef DEFINE_CONSTANT_SIGNED_DIVISION

/* Function pointers and volatile inputs prevent constant folding in the caller. */
static const volatile struct
{
    u32 (*quotient)(u32);
    u32 (*remainder)(u32);
    u32 input, expected_quotient, expected_remainder;
} constant_unsigned_division_cases[] =
{
    /* divisor 3 */
    {constant_quotient_u3, constant_remainder_u3, 0xfffffffful, 0x55555555ul, 0x00000000ul},
    {constant_quotient_u3, constant_remainder_u3, 0x00000002ul, 0x00000000ul, 0x00000002ul},
    {constant_quotient_u3, constant_remainder_u3, 0x00000003ul, 0x00000001ul, 0x00000000ul},
    {constant_quotient_u3, constant_remainder_u3, 0x12bb4a89ul, 0x063e6e2dul, 0x00000002ul},
    {constant_quotient_u3, constant_remainder_u3, 0x00000000ul, 0x00000000ul, 0x00000000ul},
    {constant_quotient_u3, constant_remainder_u3, 0x00000001ul, 0x00000000ul, 0x00000001ul},
    /* divisor 7 */
    {constant_quotient_u7, constant_remainder_u7, 0xfffffffful, 0x24924924ul, 0x00000003ul},
    {constant_quotient_u7, constant_remainder_u7, 0x00000006ul, 0x00000000ul, 0x00000006ul},
    {constant_quotient_u7, constant_remainder_u7, 0x00000007ul, 0x00000001ul, 0x00000000ul},
    {constant_quotient_u7, constant_remainder_u7, 0xa34a9754ul, 0x1753cc79ul, 0x00000005ul},
    /* divisor 10 */
    {constant_quotient_u10, constant_remainder_u10, 0xfffffffful, 0x19999999ul, 0x00000005ul},
    {constant_quotient_u10, constant_remainder_u10, 0x00000009ul, 0x00000000ul, 0x00000009ul},
    {constant_quotient_u10, constant_remainder_u10, 0x8540e75dul, 0x0d534a56ul, 0x00000001ul},
    /* divisor 26 */
    {constant_quotient_u26, constant_remainder_u26, 0xfffffffful, 0x09d89d89ul, 0x00000015ul},
    {constant_quotient_u26, constant_remainder_u26, 0x00000019ul, 0x00000000ul, 0x00000019ul},
    {constant_quotient_u26, constant_remainder_u26, 0x838e3b6ful, 0x050f510eul, 0x00000003ul},
    /* divisor 94 */
    {constant_quotient_u94, constant_remainder_u94, 0xfffffffful, 0x02b93105ul, 0x00000029ul},
    {constant_quotient_u94, constant_remainder_u94, 0x0000005dul, 0x00000000ul, 0x0000005dul},
    {constant_quotient_u94, constant_remainder_u94, 0x5b5559dbul, 0x00f8bcdeul, 0x00000057ul},
    /* divisor 65537 */
    {constant_quotient_u65537, constant_remainder_u65537, 0xfffffffful, 0x0000fffful, 0x00000000ul},
    {constant_quotient_u65537, constant_remainder_u65537, 0x00010000ul, 0x00000000ul, 0x00010000ul},
    {constant_quotient_u65537, constant_remainder_u65537, 0x00010001ul, 0x00000001ul, 0x00000000ul},
    {constant_quotient_u65537, constant_remainder_u65537, 0x413015b0ul, 0x0000412ful, 0x0000d481ul},
    /* divisor 2147483649 */
    {constant_quotient_u2147483649, constant_remainder_u2147483649, 0xfffffffful, 0x00000001ul, 0x7ffffffeul},
    {constant_quotient_u2147483649, constant_remainder_u2147483649, 0x80000000ul, 0x00000000ul, 0x80000000ul},
    {constant_quotient_u2147483649, constant_remainder_u2147483649, 0x8f2fa128ul, 0x00000001ul, 0x0f2fa127ul},
    /* divisor 4294967295 */
    {constant_quotient_u4294967295, constant_remainder_u4294967295, 0xfffffffful, 0x00000001ul, 0x00000000ul},
    {constant_quotient_u4294967295, constant_remainder_u4294967295, 0xfffffffeul, 0x00000000ul, 0xfffffffeul},
    {constant_quotient_u4294967295, constant_remainder_u4294967295, 0x914cd53cul, 0x00000000ul, 0x914cd53cul},
};

static const volatile struct
{
    s32 (*quotient)(s32);
    s32 (*remainder)(s32);
    u32 input, expected_quotient, expected_remainder;
} constant_signed_division_cases[] =
{
    /* divisor 3 */
    {constant_quotient_p3, constant_remainder_p3, 0x80000000ul, 0xd5555556ul, 0xfffffffeul},
    {constant_quotient_p3, constant_remainder_p3, 0x7ffffffful, 0x2aaaaaaaul, 0x00000001ul},
    {constant_quotient_p3, constant_remainder_p3, 0x2c77d322ul, 0x0ed29bb6ul, 0x00000000ul},
    {constant_quotient_p3, constant_remainder_p3, 0x00000000ul, 0x00000000ul, 0x00000000ul},
    /* divisor 7 */
    {constant_quotient_p7, constant_remainder_p7, 0x80000000ul, 0xedb6db6eul, 0xfffffffeul},
    {constant_quotient_p7, constant_remainder_p7, 0x7ffffffful, 0x12492492ul, 0x00000001ul},
    {constant_quotient_p7, constant_remainder_p7, 0xc862ccdcul, 0xf80e1d44ul, 0x00000000ul},
    /* divisor 10 */
    {constant_quotient_p10, constant_remainder_p10, 0x80000000ul, 0xf3333334ul, 0xfffffff8ul},
    {constant_quotient_p10, constant_remainder_p10, 0x7ffffffful, 0x0cccccccul, 0x00000007ul},
    {constant_quotient_p10, constant_remainder_p10, 0x7072d613ul, 0x0b3eaf01ul, 0x00000009ul},
    /* divisor 26 */
    {constant_quotient_p26, constant_remainder_p26, 0x80000000ul, 0xfb13b13cul, 0xffffffe8ul},
    {constant_quotient_p26, constant_remainder_p26, 0x7ffffffful, 0x04ec4ec4ul, 0x00000017ul},
    {constant_quotient_p26, constant_remainder_p26, 0xde0899ddul, 0xfeb18fc4ul, 0xfffffff5ul},
    /* divisor 94 */
    {constant_quotient_p94, constant_remainder_p94, 0x80000000ul, 0xfea3677eul, 0xffffffbcul},
    {constant_quotient_p94, constant_remainder_p94, 0x7ffffffful, 0x015c9882ul, 0x00000043ul},
    {constant_quotient_p94, constant_remainder_p94, 0x3c6e74ddul, 0x00a4944eul, 0x00000039ul},
    /* divisor 65537 */
    {constant_quotient_p65537, constant_remainder_p65537, 0x80000000ul, 0xffff8001ul, 0xffff7ffful},
    {constant_quotient_p65537, constant_remainder_p65537, 0x7ffffffful, 0x00007ffful, 0x00008000ul},
    {constant_quotient_p65537, constant_remainder_p65537, 0xce866757ul, 0xffffce87ul, 0xffff98d0ul},
    /* divisor 2147483647 */
    {constant_quotient_p2147483647, constant_remainder_p2147483647, 0x80000000ul, 0xfffffffful, 0xfffffffful},
    {constant_quotient_p2147483647, constant_remainder_p2147483647, 0x7ffffffful, 0x00000001ul, 0x00000000ul},
    {constant_quotient_p2147483647, constant_remainder_p2147483647, 0x634cd276ul, 0x00000000ul, 0x634cd276ul},
    /* divisor -3 */
    {constant_quotient_n3, constant_remainder_n3, 0x80000000ul, 0x2aaaaaaaul, 0xfffffffeul},
    {constant_quotient_n3, constant_remainder_n3, 0x7ffffffful, 0xd5555556ul, 0x00000001ul},
    {constant_quotient_n3, constant_remainder_n3, 0xdf53a206ul, 0x0ae41f53ul, 0xfffffffful},
    /* divisor -7 */
    {constant_quotient_n7, constant_remainder_n7, 0x80000000ul, 0x12492492ul, 0xfffffffeul},
    {constant_quotient_n7, constant_remainder_n7, 0x7ffffffful, 0xedb6db6eul, 0x00000001ul},
    {constant_quotient_n7, constant_remainder_n7, 0x7b2a55e0ul, 0xee67aa97ul, 0x00000001ul},
    /* divisor -10 */
    {constant_quotient_n10, constant_remainder_n10, 0x80000000ul, 0x0cccccccul, 0xfffffff8ul},
    {constant_quotient_n10, constant_remainder_n10, 0x7ffffffful, 0xf3333334ul, 0x00000007ul},
    {constant_quotient_n10, constant_remainder_n10, 0xc9ceadbeul, 0x056b5506ul, 0xfffffffaul},
    /* divisor -26 */
    {constant_quotient_n26, constant_remainder_n26, 0x80000000ul, 0x04ec4ec4ul, 0xffffffe8ul},
    {constant_quotient_n26, constant_remainder_n26, 0x7ffffffful, 0xfb13b13cul, 0x00000017ul},
    {constant_quotient_n26, constant_remainder_n26, 0x6788ed49ul, 0xfc04946aul, 0x0000000dul},
    /* divisor -94 */
    {constant_quotient_n94, constant_remainder_n94, 0x80000000ul, 0x015c9882ul, 0xffffffbcul},
    {constant_quotient_n94, constant_remainder_n94, 0x7ffffffful, 0xfea3677eul, 0x00000043ul},
    {constant_quotient_n94, constant_remainder_n94, 0xafb38bb4ul, 0x00daaf88ul, 0xffffffa4ul},
    /* divisor -65537 */
    {constant_quotient_n65537, constant_remainder_n65537, 0x80000000ul, 0x00007ffful, 0xffff7ffful},
    {constant_quotient_n65537, constant_remainder_n65537, 0x7ffffffful, 0xffff8001ul, 0x00008000ul},
    {constant_quotient_n65537, constant_remainder_n65537, 0x78807f86ul, 0xffff8780ul, 0x00000706ul},
    /* divisor -2147483647 */
    {constant_quotient_n2147483647, constant_remainder_n2147483647, 0x80000000ul, 0x00000001ul, 0xfffffffful},
    {constant_quotient_n2147483647, constant_remainder_n2147483647, 0x7ffffffful, 0xfffffffful, 0x00000000ul},
    {constant_quotient_n2147483647, constant_remainder_n2147483647, 0xcf3e9295ul, 0x00000000ul, 0xcf3e9295ul},
    /* Power-of-two divisors, including negative nonmultiples. */
    {constant_quotient_p2, constant_remainder_p2, 0x80000000ul, 0xc0000000ul, 0x00000000ul},
    {constant_quotient_p2, constant_remainder_p2, 0x7ffffffful, 0x3ffffffful, 0x00000001ul},
    {constant_quotient_p2, constant_remainder_p2, 0xfffffff9ul, 0xfffffffdul, 0xfffffffful},
    {constant_quotient_p4, constant_remainder_p4, 0x80000000ul, 0xe0000000ul, 0x00000000ul},
    {constant_quotient_p4, constant_remainder_p4, 0x7ffffffful, 0x1ffffffful, 0x00000003ul},
    {constant_quotient_p4, constant_remainder_p4, 0xfffffff9ul, 0xfffffffful, 0xfffffffdul},
    {constant_quotient_n8, constant_remainder_n8, 0x80000000ul, 0x10000000ul, 0x00000000ul},
    {constant_quotient_n8, constant_remainder_n8, 0x7ffffffful, 0xf0000001ul, 0x00000007ul},
    {constant_quotient_n8, constant_remainder_n8, 0xfffffff9ul, 0x00000000ul, 0xfffffff9ul},
};

/* Return the failing case: 0x40/0x50 products, 0x60/0x90 div/rem,
 * 0x80 native products, 0xa0/0xb0 native div/rem, 0xc8 small products. */
static __attribute__((noinline)) u16 check_constant_arithmetic(void)
{
    for (unsigned i = 0; i < sizeof(constant_widen_cases) /
                              sizeof(constant_widen_cases[0]); ++i)
    {
        u32 a = constant_widen_cases[i].a;
        u32 b = constant_widen_cases[i].b;
        u64 unsigned_product = constant_widen_cases[i].unsigned_product;
        u64 signed_product = constant_widen_cases[i].signed_product;
        if (constant_widen_unsigned(a, b) != unsigned_product ||
            (a != b && constant_widen_unsigned(b, a) != unsigned_product))
            return (u16)(0x40u + i);
        if ((u64)constant_widen_signed((s32)a, (s32)b) != signed_product ||
            (a != b &&
             (u64)constant_widen_signed((s32)b, (s32)a) != signed_product))
            return (u16)(0x50u + i);
    }

    for (unsigned i = 0; i < sizeof(constant_unsigned_division_cases) /
                              sizeof(constant_unsigned_division_cases[0]); ++i)
    {
        u32 input = constant_unsigned_division_cases[i].input;
        u32 quotient = constant_unsigned_division_cases[i].quotient(input);
        u32 remainder = constant_unsigned_division_cases[i].remainder(input);
        if (quotient != constant_unsigned_division_cases[i].expected_quotient ||
            remainder != constant_unsigned_division_cases[i].expected_remainder)
            return (u16)(0x60u + i);
    }

    for (unsigned i = 0; i < sizeof(constant_signed_division_cases) /
                              sizeof(constant_signed_division_cases[0]); ++i)
    {
        s32 input = (s32)constant_signed_division_cases[i].input;
        s32 quotient = constant_signed_division_cases[i].quotient(input);
        s32 remainder = constant_signed_division_cases[i].remainder(input);
        if ((u32)quotient != constant_signed_division_cases[i].expected_quotient ||
            (u32)remainder != constant_signed_division_cases[i].expected_remainder)
            return (u16)(0x90u + i);
    }
#if !defined(__RISCC_NANO__)
    for (unsigned i = 0; i < sizeof(constant_native_unsigned_divrem_cases) /
                              sizeof(constant_native_unsigned_divrem_cases[0]); ++i)
    {
        constant_native remainder;
        constant_native quotient =
            constant_native_unsigned_divrem_cases[i].function(
                constant_native_unsigned_divrem_cases[i].input, &remainder);
        if (quotient != constant_native_unsigned_divrem_cases[i].expected_quotient ||
            remainder != constant_native_unsigned_divrem_cases[i].expected_remainder)
            return (u16)(0x140u + i);
    }

    for (unsigned i = 0; i < sizeof(constant_native_signed_divrem_cases) /
                              sizeof(constant_native_signed_divrem_cases[0]); ++i)
    {
        constant_signed_native remainder;
        constant_signed_native quotient =
            constant_native_signed_divrem_cases[i].function(
                (constant_signed_native)constant_native_signed_divrem_cases[i].input,
                &remainder);
        if ((constant_native)quotient !=
                constant_native_signed_divrem_cases[i].expected_quotient ||
            (constant_native)remainder !=
                constant_native_signed_divrem_cases[i].expected_remainder)
            return (u16)(0x180u + i);
    }

    for (unsigned i = 0; i < sizeof(constant_native_product_cases) /
                              sizeof(constant_native_product_cases[0]); ++i)
    {
        constant_native a = constant_native_product_cases[i].a;
        constant_native b = constant_native_product_cases[i].b;
        constant_signed_native sa = (constant_signed_native)a;
        constant_signed_native sb = (constant_signed_native)b;
        constant_double_native uf = constant_native_product_cases[i].unsigned_full;
        constant_double_native sf = constant_native_product_cases[i].signed_full;
        constant_native uh = constant_native_product_cases[i].unsigned_high;
        constant_native sh = constant_native_product_cases[i].signed_high;
        if (constant_native_product_unsigned(a, b) != uf ||
            constant_native_product_signed(sa, sb) != sf ||
            constant_native_high_unsigned(a, b) != uh ||
            constant_native_high_signed(sa, sb) != sh ||
            (a != b &&
             (constant_native_product_unsigned(b, a) != uf ||
              constant_native_product_signed(sb, sa) != sf ||
              constant_native_high_unsigned(b, a) != uh ||
              constant_native_high_signed(sb, sa) != sh)))
            return (u16)(0x80u + i);
        if (a == b &&
            (constant_native_square_unsigned(a) != uf ||
             constant_native_square_signed(sa) != sf ||
             constant_native_square_high_unsigned(a) != uh ||
             constant_native_square_high_signed(sa) != sh))
            return (u16)(0x80u + i);
        if ((b & 4u) &&
            (constant_native_large_unsigned(a, b) != uf ||
             constant_native_large_signed(sa, b) != sf))
            return (u16)(0x80u + i);
#if defined(__RISCC_FULL__)
        if (b >= 4u &&
            (__riscc_umulwide_large(a, b) != uf ||
             (constant_double_native)__riscc_smulwide_large(sa, sb) != sf))
            return (u16)(0x80u + i);
#endif
    }

    for (unsigned i = 0; i < sizeof(constant_small_multiply_cases) /
                              sizeof(constant_small_multiply_cases[0]); ++i)
    {
        constant_double_native value = constant_small_multiply_cases[i].input;
        for (unsigned j = 0; j < sizeof(constant_multipliers) /
                                  sizeof(constant_multipliers[0]); ++j)
            if (constant_multipliers[j](value) !=
                constant_small_multiply_cases[i].expected[j])
                return (u16)(0xc8u + 6u * i + j);
    }
#endif
    return 0;
}

#endif
