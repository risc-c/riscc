/* Functional compiler test for the optional mixed-bank add instruction. */

typedef unsigned int word_t;
typedef __UINT16_TYPE__ result_t;

#define RESULT_WORD (*(volatile result_t *)0xfffeu)

/* These are deliberately volatile: the compiler must keep the values as
 * runtime inputs while treating each local copy as loop-invariant. */
static volatile word_t addend_input[9] = {
    (word_t)0x1001u, (word_t)0x2003u, (word_t)0x3007u,
    (word_t)0x4011u, (word_t)0x5021u, (word_t)0x6041u,
    (word_t)0x7081u, (word_t)0x8101u, (word_t)0x0005u
};
static volatile word_t iteration_input = (word_t)3u;
static volatile word_t loop_output[24];
static volatile word_t call_output[30];

static void fail(result_t code)
{
    RESULT_WORD = (result_t)(0xd000u | code);
    for (;;)
        ;
}

/* Keep a separate call between uses of the two invariant addends.  This
 * makes the caller preserve any S5/S6 allocation across a real call. */
static __attribute__((noinline)) word_t perturb(word_t value)
{
    volatile word_t scratch = (word_t)(value ^ (word_t)0x1357u);
    scratch = (word_t)(scratch + (word_t)0x0023u);
    return (word_t)(scratch ^ (word_t)0x2468u);
}

static __attribute__((noinline)) word_t addend_loop(void)
{
    word_t a0 = addend_input[0];
    word_t a1 = addend_input[1];
    word_t a2 = addend_input[2];
    word_t a3 = addend_input[3];
    word_t a4 = addend_input[4];
    word_t a5 = addend_input[5];
    word_t a6 = addend_input[6];
    word_t a7 = addend_input[7];
    word_t value = addend_input[8];
    word_t count = (word_t)((iteration_input & (word_t)3u) | (word_t)1u);
    word_t i;

    for (i = 0; i != count; ++i)
    {
        value = (word_t)(value + a0); loop_output[i * 8 + 0] = value;
        value = (word_t)(value + a1); loop_output[i * 8 + 1] = value;
        value = (word_t)(value + a2); loop_output[i * 8 + 2] = value;
        value = (word_t)(value + a3); loop_output[i * 8 + 3] = value;
        value = (word_t)(value + a4); loop_output[i * 8 + 4] = value;
        value = (word_t)(value + a5); loop_output[i * 8 + 5] = value;
        value = (word_t)(value + a6); loop_output[i * 8 + 6] = value;
        value = (word_t)(value + a7); loop_output[i * 8 + 7] = value;
    }
    return value;
}

static __attribute__((noinline)) word_t addend_calls(void)
{
    word_t a0 = addend_input[0];
    word_t a1 = addend_input[1];
    word_t a2 = addend_input[2];
    word_t a3 = addend_input[3];
    word_t a4 = addend_input[4];
    word_t a5 = addend_input[5];
    word_t a6 = addend_input[6];
    word_t a7 = addend_input[7];
    word_t value = addend_input[8];
    word_t count = (word_t)((iteration_input & (word_t)3u) | (word_t)1u);
    word_t i;

    for (i = 0; i != count; ++i)
    {
        value = (word_t)(value + a0); call_output[i * 10 + 0] = value;
        value = (word_t)(value + a1); call_output[i * 10 + 1] = value;
        value = (word_t)(value + a2); call_output[i * 10 + 2] = value;
        value = (word_t)(value + a3); call_output[i * 10 + 3] = value;
        value = (word_t)(value + a4); call_output[i * 10 + 4] = value;
        value = (word_t)(value + a5); call_output[i * 10 + 5] = value;
        value = perturb(value);       call_output[i * 10 + 6] = value;
        value = (word_t)(value + a6); call_output[i * 10 + 7] = value;
        value = perturb(value);       call_output[i * 10 + 8] = value;
        value = (word_t)(value + a7); call_output[i * 10 + 9] = value;
    }
    return value;
}

static word_t expected_perturb(word_t value)
{
    value = (word_t)((value ^ (word_t)0x1357u) + (word_t)0x0023u);
    return (word_t)(value ^ (word_t)0x2468u);
}

int main(void)
{
    word_t expected;
    word_t loop_result = addend_loop();
    word_t call_result = addend_calls();
    word_t count = (word_t)((iteration_input & (word_t)3u) | (word_t)1u);
    word_t i;

    expected = addend_input[8];
    for (i = 0; i != count; ++i)
    {
        expected = (word_t)(expected + addend_input[0]);
        if (loop_output[i * 8 + 0] != expected) fail(1);
        expected = (word_t)(expected + addend_input[1]);
        if (loop_output[i * 8 + 1] != expected) fail(2);
        expected = (word_t)(expected + addend_input[2]);
        if (loop_output[i * 8 + 2] != expected) fail(3);
        expected = (word_t)(expected + addend_input[3]);
        if (loop_output[i * 8 + 3] != expected) fail(4);
        expected = (word_t)(expected + addend_input[4]);
        if (loop_output[i * 8 + 4] != expected) fail(5);
        expected = (word_t)(expected + addend_input[5]);
        if (loop_output[i * 8 + 5] != expected) fail(6);
        expected = (word_t)(expected + addend_input[6]);
        if (loop_output[i * 8 + 6] != expected) fail(7);
        expected = (word_t)(expected + addend_input[7]);
        if (loop_output[i * 8 + 7] != expected) fail(8);
    }

    expected = addend_input[8];
    for (i = 0; i != count; ++i)
    {
        expected = (word_t)(expected + addend_input[0]);
        if (call_output[i * 10 + 0] != expected) fail(9);
        expected = (word_t)(expected + addend_input[1]);
        if (call_output[i * 10 + 1] != expected) fail(10);
        expected = (word_t)(expected + addend_input[2]);
        if (call_output[i * 10 + 2] != expected) fail(11);
        expected = (word_t)(expected + addend_input[3]);
        if (call_output[i * 10 + 3] != expected) fail(12);
        expected = (word_t)(expected + addend_input[4]);
        if (call_output[i * 10 + 4] != expected) fail(13);
        expected = (word_t)(expected + addend_input[5]);
        if (call_output[i * 10 + 5] != expected) fail(14);
        expected = expected_perturb(expected);
        if (call_output[i * 10 + 6] != expected) fail(15);
        expected = (word_t)(expected + addend_input[6]);
        if (call_output[i * 10 + 7] != expected) fail(16);
        expected = expected_perturb(expected);
        if (call_output[i * 10 + 8] != expected) fail(17);
        expected = (word_t)(expected + addend_input[7]);
        if (call_output[i * 10 + 9] != expected) fail(18);
    }

    /* The returned values also force the loop-carried results to stay live. */
    if (loop_result != (word_t)loop_output[count * 8 - 1]) fail(19);
    if (call_result != (word_t)call_output[count * 10 - 1]) fail(20);
    RESULT_WORD = (result_t)0x600d;
    return 0;
}
