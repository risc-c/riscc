/* The double-word ABI is identical on RC16 and RC32 apart from stride.
 * Accumulate the two truncated cross terms before MULLHU replaces r1. */
#ifdef __RISCC_MULLHU__
        .macro RISCC_DOUBLE_PRODUCT name, stride
        .section .text.\name,"ax",@progbits
        .p2align 1
        .global \name
        .hidden \name
        .type \name,@function
\name:
        LD      r0, [r7 + \stride]
        LD      r3, [r7 + 0]
        MUL     r0, r1, r0
        MUL     r2, r2, r3
        ADD     r2, r2, r0
        MULLHU  r0, r1, r3
        ADD     r2, r2, r1
        MOV     r1, r0
        RET     S3
        .size \name, . - \name
        .endm
#ifdef __RISCC_RC32__
        RISCC_DOUBLE_PRODUCT __muldi3, 4
#else
        RISCC_DOUBLE_PRODUCT __mulsi3, 2
#endif

/* For each negative input, subtract the other input from the unsigned
 * high half. For a square the correction is twice the original input. */
        .macro RISCC_PAIRED name, signed, square
        .section .text.\name,"ax",@progbits
        .p2align 1
        .global \name
        .hidden \name
        .type \name,@function
\name:
        .if !\square
        .global \name\()_large
        .hidden \name\()_large
        .type \name\()_large,@function
\name\()_large:
        .else
        MOV     r2, r1
        .endif
        .if \signed
        MOV     r0, r1
        .if \square
        MULLHU  r1, r2, r1
        BGEZ    .Ldone\@
        ADD     r0, r0, r0
        SUB     r2, r2, r0
        .else
        LDI     r3, 0
        BGEZ    .Lright\@
        MOV     r3, r2
.Lright\@:
        MOV     r0, r2
        BGEZ    .Lproduct\@
        ADD     r3, r3, r1
.Lproduct\@:
        MULLHU  r1, r2, r1
        SUB     r2, r2, r3
        .endif
.Ldone\@:
        .else
        MULLHU  r1, r2, r1
        .endif
        RET     S3
        .size \name, . - \name
        .if !\square
        .size \name\()_large, . - \name\()_large
        .endif
        .endm

        RISCC_PAIRED __riscc_umulwide, 0, 0
        RISCC_PAIRED __riscc_smulwide, 1, 0
        RISCC_PAIRED __riscc_usquarewide, 0, 1
        RISCC_PAIRED __riscc_ssquarewide, 1, 1
#elif defined(__RISCC_FULL__)
/* Four half-word products suffice. Signed upper limbs and arithmetic
 * carry shifts produce the signed high half directly. */
        .macro RISCC_MUL_HALF_SHIFT op, dst, src
        \op \dst, \src, 8
#ifdef __RISCC_RC32__
        \op \dst, \dst, 8
#endif
        .endm

        /* r1:r2 in/out, clobbers r0 and r3:r5. */
        .macro RISCC_HALF_PRODUCT high_shift, mask
#ifdef __RISCC_RC32__
        LDPC    r0, \mask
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
#ifndef __OPTIMIZE_SIZE__
        /* A single test admits all factors outside 0..3. */
        SRLI    r0, r2, 2
        BNEZ    .Lgeneral\@
        MOV     r0, r2
        BEQZ    .Lzero\@
        CMPI    r2, 1
        BEQZ    .Lidentity\@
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
.Lzero\@:
        LDI     r1, 0
        LDI     r2, 0
        RET     s3
        .size \name, . - \name

        /* Discard dispatch when only the compiler's _large entry is used. */
        .section .text.\name\()_large,"ax",@progbits
#ifdef __RISCC_RC32__
        .p2align 2
#else
        .p2align 1
#endif
#endif
        .global \name\()_large
        .hidden \name\()_large
        .type \name\()_large,@function
\name\()_large:
.Lgeneral\@:
        MTS     s2, r4
        MTS     s7, r5
        RISCC_HALF_PRODUCT \high_shift, .Lmask\@
        MFS     r5, s7
        MFS     r4, s2
        RET     s3
#ifdef __OPTIMIZE_SIZE__
        .size \name, . - \name
#endif
        .size \name\()_large, . - \name\()_large
#ifdef __RISCC_RC32__
        .p2align 2
.Lmask\@:
        .long 65535
#endif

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
        RISCC_MUL_HALF_SHIFT \high_shift, r0, r1
#ifndef __OPTIMIZE_SIZE__
        BEQZ    .Lhalf\@
#endif
#ifdef __RISCC_RC32__
        LDPC    r3, .Lmask\@
        AND     r2, r1, r3
#else
        MOV     r2, r1
        ANDI    r2, 255
#endif
        MUL     r3, r0, r2
        MUL     r2, r2, r2
        MUL     r1, r0, r0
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
#ifndef __OPTIMIZE_SIZE__
.Lhalf\@:
        MUL     r1, r1, r1
        LDI     r2, 0
        RET     s3
#endif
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
