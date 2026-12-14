/* Native-word multiplication with a twice-native-word result.
 *
 * r1/r2 hold the native operands and return the low/high product. Four
 * half-word products suffice. Signed high limbs and arithmetic carry shifts
 * produce the signed result directly; their intermediate cross sums fit in
 * one signed word. P0 and the low limbs always use unsigned bit patterns.
 *
 * The general path preserves r4/r5 in caller-saved S2/S7 and leaves r6 alone.
 * Zero, identity, and multiplication by two or three need no saved registers.
 * The _large entry skips second-operand dispatch when its caller proves that
 * operand exceeds three. It retains the first-operand zero fast path. Both
 * entries share the product body and zero result without duplicating code.
 */
#ifdef __RISCC_FULL__

        .macro RISCC_MUL_HALF_SHIFT op, dst, src
        \op \dst, \src, 8
#ifdef __RISCC_RC32__
        \op \dst, \dst, 8
#endif
        .endm

        .macro RISCC_NATIVE_PRODUCT name, high_shift, signed=0
        .section .text.\name,"ax",@progbits
#ifdef __RISCC_RC32__
        .p2align 2
#else
        .p2align 1
#endif
        .global \name
        .hidden \name
        .type \name,@function
\name:
        MOV     r0, r1
        BEQZ    .Lzero\@
        MOV     r0, r2
        BEQZ    .Lzero\@
        CMPI    r2, 1
        BEQZ    .Lidentity\@
        LDI     r0, 3
        SLTU    r0, r0, r2
        BNEZ    .Lgeneral\@
.Lsmall\@:
        LDI     r0, 0
        SLT     r3, r1, r0
        CMPI    r2, 3
        BEQZ    .Ltriple\@
        ADD     r1, r1, r1
        .if \signed
        LDI     r2, 0
        SUB     r2, r2, r3
        .else
        MOV     r2, r3
        .endif
        RET     s3
.Ltriple\@:
        ADD     r2, r1, r1
        ADD     r1, r1, r2
        SLTU    r2, r1, r2
        .if \signed
        ADD     r3, r3, r3
        SUB     r2, r2, r3
        .else
        ADD     r2, r2, r3
        .endif
        RET     s3
.Lidentity\@:
        .if \signed
        LDI     r0, 0
        SLT     r2, r1, r0
        SUB     r2, r0, r2
        .else
        LDI     r2, 0
        .endif
        RET     s3
        .size \name, . - \name

        .section .text.\name\()_large,"ax",@progbits
#ifdef __RISCC_RC32__
        .p2align 2
#else
        .p2align 1
#endif
        .global \name\()_large
        .hidden \name\()_large
        .type \name\()_large,@function
\name\()_large:
        MOV     r0, r1
        BEQZ    .Lzero\@
.Lgeneral\@:
        MTS     s2, r4
        MTS     s7, r5
#ifdef __RISCC_RC32__
        LDPC    r0, .Lmask\@
#else
        LDI     r0, 255
#endif
        AND     r3, r1, r0
        AND     r4, r2, r0
        RISCC_MUL_HALF_SHIFT \high_shift, r1, r1
        RISCC_MUL_HALF_SHIFT \high_shift, r2, r2
        MUL     r5, r3, r4
        MUL     r4, r1, r4
        // Consume both high limbs before reusing r2 for the carries.
        MUL     r1, r1, r2
        MUL     r3, r3, r2
        RISCC_MUL_HALF_SHIFT SRLI, r2, r5
        ADD     r4, r4, r2
        RISCC_MUL_HALF_SHIFT \high_shift, r2, r4
        ADD     r2, r1, r2
        AND     r4, r4, r0
        ADD     r4, r4, r3
        AND     r5, r5, r0
        RISCC_MUL_HALF_SHIFT SLLI, r1, r4
        OR      r1, r1, r5
        RISCC_MUL_HALF_SHIFT \high_shift, r4, r4
        ADD     r2, r2, r4
        MFS     r5, s7
        MFS     r4, s2
        RET     s3
        .size \name\()_large, . - \name\()_large
#ifdef __RISCC_RC32__
        .p2align 2
.Lmask\@:
        .long 65535
#endif

        .section .text.\name\()_zero,"ax",@progbits
        .p2align 1
.Lzero\@:
        LDI     r1, 0
        LDI     r2, 0
        RET     s3
        .endm

        RISCC_NATIVE_PRODUCT __riscc_umulwide, SRLI
        RISCC_NATIVE_PRODUCT __riscc_smulwide, SRAI, 1

/* For a = high * B + low, a squared is
 * high*high * B*B + 2*high*low * B + low*low.
 * Shift the cross product by H-1 for its high contribution and H+1 for
 * its low contribution, then add the low-word carry. The signed cross
 * product fits in one signed word. Only caller-saved registers are needed.
 */
        .macro RISCC_NATIVE_SQUARE name, high_shift
        .section .text.\name,"ax",@progbits
#ifdef __RISCC_RC32__
        .p2align 2
#else
        .p2align 1
#endif
        .global \name
        .hidden \name
        .type \name,@function
\name:
        SRLI    r0, r1, 1
        BEQZ    .Lsmall\@
        SRLI    r0, r0, 1
        BEQZ    .Ltiny\@
#ifdef __RISCC_RC32__
        LDPC    r0, .Lmask\@
#else
        LDI     r0, 255
#endif
        AND     r2, r1, r0
        RISCC_MUL_HALF_SHIFT \high_shift, r1, r1
        MOV     r0, r1
        BEQZ    .Lhalf\@
        MUL     r3, r1, r2
        MUL     r2, r2, r2
        MUL     r1, r1, r1
        \high_shift r0, r3, 7
#ifdef __RISCC_RC32__
        \high_shift r0, r0, 8
#endif
        ADD     r1, r1, r0
        RISCC_MUL_HALF_SHIFT SLLI, r3, r3
        SLLI    r3, r3, 1
        ADD     r3, r3, r2
        SLTU    r0, r3, r2
        ADD     r2, r1, r0
        MOV     r1, r3
        RET     s3
.Lsmall\@:
        LDI     r2, 0
        RET     s3
.Ltiny\@:
        // For the remaining two-bit inputs, x*x = 5*x - 6.
        SLLI    r0, r1, 2
        ADD     r1, r1, r0
        ADDI    r1, -6
        LDI     r2, 0
        RET     s3
.Lhalf\@:
        MUL     r1, r2, r2
        LDI     r2, 0
        RET     s3
        .size \name, . - \name
#ifdef __RISCC_RC32__
        .p2align 2
.Lmask\@:
        .long 65535
#endif
        .endm

        RISCC_NATIVE_SQUARE __riscc_usquarewide, SRLI
        RISCC_NATIVE_SQUARE __riscc_ssquarewide, SRAI
#endif
