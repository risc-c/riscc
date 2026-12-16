#include "riscc_compiler_features.h"

union feature_float_bits
{
    float value;
    u32 bits;
};

union feature_double_bits
{
    double value;
    u64 bits;
};

struct feature_float_case
{
    u32 left;
    u32 right;
    u32 expected;
};

static volatile float float_left = 1.5f;
static volatile float float_right = 2.25f;
static volatile double double_left = 1.5;
static volatile double double_right = 2.0;
static volatile s16 signed16 = -1234;
static volatile u16 unsigned16 = 60000u;
static volatile s32 signed32 = -123456l;
static volatile u32 unsigned32 = 0xf0000000ul;
static volatile s64 signed64 = -0x100000000ll;
static volatile u64 unsigned64 = 0x100000000ull;

static volatile struct feature_float_case float_add_cases[] =
{
    {0x3f812345ul, 0x3fcabcdeul, 0x4025f012ul},
    {0x3ffffffful, 0x3f800001ul, 0x40400000ul},
    {0x41234567ul, 0xbedcba98ul, 0x411c5f92ul},
    {0x3fabcdeful, 0xbf987654ul, 0x3e1abcd8ul},
    {0x7eabcdeful, 0x00812345ul, 0x7eabcdeful},
    {0x3f800001ul, 0x33800000ul, 0x3f800002ul},
    {0x3f800000ul, 0x33800000ul, 0x3f800000ul},
    {0x00812345ul, 0x00876543ul, 0x01044444ul},
    {0x00000001ul, 0x00000001ul, 0x00000002ul},
    {0x007ffffful, 0x00000001ul, 0x00800000ul},
    {0x3f800000ul, 0x33800000ul, 0x3f800000ul},
    {0x3f800001ul, 0x33800000ul, 0x3f800002ul},
    {0x7f7ffffful, 0x7f7ffffful, 0x7f800000ul},
    {0x80000000ul, 0x80000000ul, 0x80000000ul},
    {0x3f800000ul, 0xbf800000ul, 0x00000000ul},
    {0x7f800001ul, 0x3f800000ul, 0x7fc00001ul},
    {0x7f800000ul, 0xff800000ul, 0x7fc00000ul}
};

static volatile struct feature_float_case float_multiply_cases[] =
{
    {0x3f812345ul, 0x3fcabcdeul, 0x3fcc8a35ul},
    {0x3ffffffful, 0x3ffffffful, 0x407ffffeul},
    {0x3f800001ul, 0x3f800001ul, 0x3f800002ul},
    {0x41234567ul, 0x3edcba98ul, 0x408cc6a6ul},
    {0x7eabcdeful, 0x00812345ul, 0x3fad54e2ul},
    {0x00fffffful, 0x4efffffful, 0x107ffffeul},
    {0x3fabcdeful, 0xbf987654ul, 0xbfcca35eul},
    {0x00812345ul, 0x3f812345ul, 0x00824921ul},
    {0x00800000ul, 0x3f000000ul, 0x00400000ul},
    {0x00fffffeul, 0x3f000000ul, 0x007ffffful},
    {0x00fffffful, 0x3f000000ul, 0x00800000ul},
    {0x80000001ul, 0x3f000000ul, 0x80000000ul},
    {0x00000001ul, 0x3f000001ul, 0x00000001ul},
    {0x00000001ul, 0x40000000ul, 0x00000002ul},
    {0x00000001ul, 0x3f000000ul, 0x00000000ul},
    {0x00000003ul, 0x3f000000ul, 0x00000002ul},
    {0x7f7ffffful, 0x40000000ul, 0x7f800000ul},
    {0x80000000ul, 0xc0000000ul, 0x00000000ul},
    {0x7f800000ul, 0x00000000ul, 0x7fc00000ul},
    {0x7f800001ul, 0x3f800000ul, 0x7fc00001ul}
};

static volatile struct feature_float_case float_divide_cases[] =
{
    {0x3f812345ul, 0x3fcabcdeul, 0x3f23106ful},
    {0x3ffffffful, 0x3f800001ul, 0x3ffffffdul},
    {0x41234567ul, 0x3edcba98ul, 0x41bd5c5ful},
    {0x00812345ul, 0x3f812345ul, 0x00800000ul},
    {0x3fabcdeful, 0xbf987654ul, 0xbf903d22ul},
    {0x3f800000ul, 0x40400000ul, 0x3eaaaaabul},
    {0x00800000ul, 0x40000000ul, 0x00400000ul},
    {0x80fffffful, 0x40000000ul, 0x80800000ul},
    {0x00000001ul, 0x40400000ul, 0x00000000ul},
    {0x00000001ul, 0x40000000ul, 0x00000000ul},
    {0x00000003ul, 0x40000000ul, 0x00000002ul},
    {0x7f7ffffful, 0x3f000000ul, 0x7f800000ul},
    {0x3f800000ul, 0x7f800000ul, 0x00000000ul},
    {0x00000000ul, 0x00000000ul, 0x7fc00000ul},
    {0x7f800000ul, 0x7f800000ul, 0x7fc00000ul},
    {0x7f800001ul, 0x3f800000ul, 0x7fc00001ul}
};

static u32 float_bits(float value)
{
    union feature_float_bits converted = {value};
    return converted.bits;
}

static u64 double_bits(double value)
{
    union feature_double_bits converted = {value};
    return converted.bits;
}

static float float_from_bits(u32 bits)
{
    union feature_float_bits converted = {.bits = bits};
    return converted.value;
}

static u16 test_float_edge_cases(void)
{
    static volatile s32 signed_inputs[] =
        {-16777217l, -16777219l, -2147483647l - 1};
    static volatile u32 unsigned_inputs[] =
        {0, 0x80000080ul, 0x80000180ul, 0xfffffffful};
    static volatile float float_inputs[] =
        {-65536.75f, 65536.75f, -2147483648.0f, 4294967040.0f};
    static volatile float zeros[] = {0.0f, -0.0f};
    static volatile u32 nan_bits[] = {0x7fc00001ul, 0xffc00001ul};
    u16 index;
#ifdef __RISCC_NANO__
    /*
     * Nano's size-tuned binary32 arithmetic contract covers finite normal
     * results and signed flush-to-zero inputs.  The remaining profiles
     * retain gradual underflow, overflow, infinity, and NaN arithmetic.
     */
    const u16 add_case_count = 8;
    const u16 divide_case_count = 5;
    const u16 multiply_case_count = 8;
#else
    const u16 add_case_count =
        sizeof(float_add_cases) / sizeof(float_add_cases[0]);
    const u16 multiply_case_count =
        sizeof(float_multiply_cases) / sizeof(float_multiply_cases[0]);
    const u16 divide_case_count =
        sizeof(float_divide_cases) / sizeof(float_divide_cases[0]);
#endif

    for (index = 0; index != add_case_count; ++index)
    {
        float left = float_from_bits(float_add_cases[index].left);
        float right = float_from_bits(float_add_cases[index].right);

        if (float_bits(left + right) != float_add_cases[index].expected)
            return 1;
    }
    for (index = 0; index != multiply_case_count; ++index)
    {
        float left = float_from_bits(float_multiply_cases[index].left);
        float right = float_from_bits(float_multiply_cases[index].right);

        if (float_bits(left * right) !=
            float_multiply_cases[index].expected)
            return 2;
    }
    for (index = 0; index != divide_case_count; ++index)
    {
        float left = float_from_bits(float_divide_cases[index].left);
        float right = float_from_bits(float_divide_cases[index].right);

        if (float_bits(left / right) != float_divide_cases[index].expected)
            return 3;
    }

    /* Halfway magnitudes with even and odd retained significands. */
    if (float_bits((float)signed_inputs[0]) != 0xcb800000ul ||
        float_bits((float)signed_inputs[1]) != 0xcb800002ul ||
        float_bits((float)signed_inputs[2]) != 0xcf000000ul)
        return 4;
    if (float_bits((float)unsigned_inputs[0]) != 0 ||
        float_bits((float)unsigned_inputs[1]) != 0x4f000000ul ||
        float_bits((float)unsigned_inputs[2]) != 0x4f000002ul ||
        float_bits((float)unsigned_inputs[3]) != 0x4f800000ul)
        return 5;
    if ((s32)float_inputs[0] != -65536l || (u32)float_inputs[1] != 65536ul ||
        (s32)float_inputs[2] != -2147483647l - 1 ||
        (u32)float_inputs[3] != 0xffffff00ul)
        return 6;

    for (index = 0; index != 2; ++index)
    {
        float zero = zeros[index];
        float other = zeros[1 - index];
        float nan = float_from_bits(nan_bits[index]);
        float finite = float_left;

        if ((s32)zero || (u32)zero || zero != other || zero < other ||
            zero > other || !(zero <= other) || !(zero >= other))
            return 7;
        if (nan == finite || !(nan != finite) || nan < finite ||
            nan <= finite || nan > finite || nan >= finite ||
            finite < nan || finite <= nan || finite > nan || finite >= nan)
            return 8;
    }
    return 0;
}

u16 feature_test_float(void)
{
    union feature_float_bits float_nan = {.bits = 0x7fc00000ul};
    union feature_double_bits double_nan = {.bits = 0x7ff8000000000000ull};
    struct feature_float_pair pair = {1.25f, -2.5f};
    float a = float_left;
    float b = float_right;
    double x = double_left;
    double y = double_right;

    if (float_bits(a + b) != 0x40700000ul ||
        float_bits(b - a) != 0x3f400000ul ||
        float_bits(a * b) != 0x40580000ul ||
        float_bits(b / a) != 0x3fc00000ul)
        return 1;

    if (double_bits(x + y) != 0x400c000000000000ull ||
        double_bits(y - x) != 0x3fe0000000000000ull ||
        double_bits(x * y) != 0x4008000000000000ull ||
        double_bits(y / x) != 0x3ff5555555555555ull)
        return 2;

    if (!(a < b) || !(a <= b) || !(b > a) || !(b >= a) ||
        a == b || !(a != b))
        return 3;
    if (!(x < y) || !(x <= y) || !(y > x) || !(y >= x) ||
        x == y || !(x != y))
        return 4;
    if (float_nan.value == float_nan.value ||
        !(float_nan.value != float_nan.value) ||
        double_nan.value == double_nan.value ||
        !(double_nan.value != double_nan.value))
        return 5;

    if ((s16)(float)signed16 != signed16 ||
        (u16)(float)unsigned16 != unsigned16 ||
        (s32)(float)signed32 != signed32 ||
        (u32)(float)unsigned32 != unsigned32 ||
        (s64)(float)signed64 != signed64 ||
        (u64)(float)unsigned64 != unsigned64)
        return 6;
    if ((s16)(double)signed16 != signed16 ||
        (u16)(double)unsigned16 != unsigned16 ||
        (s32)(double)signed32 != signed32 ||
        (u32)(double)unsigned32 != unsigned32 ||
        (s64)(double)signed64 != signed64 ||
        (u64)(double)unsigned64 != unsigned64)
        return 7;

    if (double_bits((double)a) != 0x3ff8000000000000ull ||
        float_bits((float)x) != 0x3fc00000ul)
        return 8;

    if (float_bits(feature_float_add(a, b)) != 0x40700000ul ||
        float_bits(feature_float_stack(1, 2, 3, a, 4)) != 0x3fc00000ul)
        return 9;
    if (double_bits(feature_double_arithmetic(x, y)) !=
            0x4008000000000000ull ||
        double_bits(feature_float_mixed(0x1234u, a, 0x5678u)) !=
            0x3ff8000000000000ull)
        return 10;

    pair = feature_float_pair_roundtrip(pair);
    if (float_bits(pair.first) != 0x3fa00000ul ||
        float_bits(pair.second) != 0xc0200000ul)
        return 11;
    if (double_bits((double)feature_long_double_roundtrip(6.5L)) !=
            0x401a000000000000ull ||
        feature_float_varargs(3, 1.25f, -2.5, 3.75L) != 0x6f10u)
        return 12;

    {
        u16 detail = test_float_edge_cases();
        if (detail)
            return (u16)(12 + detail);
    }

    return 0;
}
