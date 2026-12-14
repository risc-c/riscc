/*
 * RC16 integer multiply helpers.
 *
 * Full has a native low-half multiply, so __mulhi3 is just the instruction.
 * The other profiles use a branchless shift/add loop: turning the multiplier
 * bit into an all-zero/all-one mask avoids an unpredictable branch per bit.
 *
 * __mulsi3 receives its first 32-bit value in r1:r2 and its second on the
 * stack.  The entry code loads that operand into r3:r4 for the shared
 * implementation. On Full, the two
 * cross products only need their low halves; a byte-decomposed product
 * supplies the otherwise unavailable unsigned high half of r1*r3.  MDU
 * obtains that low/high pair directly with MULHU.
 */

#include "abi.inc"

#ifdef __RISCC_NANO__
#define MUL_RETURN NANO_RETURN
#define MUL_ARG0 8
#define MUL_ARG2 10
#define MUL_ARG4 12
#define MUL_ARG6 14
#else
#define MUL_RETURN ABI_RETURN
#define MUL_ARG0 40
#define MUL_ARG2 42
#define MUL_ARG4 44
#define MUL_ARG6 46
#endif

#ifdef __RISCC_NANO__
        .macro NANO_SAVE
        ST      r4, [r6 - 26]
        .endm

        .macro NANO_RETURN
        LD      r4, [r6 - 26]
        JMP     r7
        .endm

        .macro NANO_RETURN64
        LD      r0, [r6 - 24]
        ST      r1, [r0 + 0]
        ST      r2, [r0 + 2]
        ST      r3, [r0 + 4]
        ST      r4, [r0 + 6]
        NANO_RETURN
        .endm
#endif

#ifndef __RISCC_NANO__
        .macro ABI_SAVE
        /* Reserve the local scratch area for a nested ABI frame. */
        ADDI    r7, -32
        MTS     s2, r4
        ST      r5, [r7 + 2]
        ST      r6, [r7 + 4]
        .endm

        .macro ABI_RETURN
        MFS     r4, s2
        LD      r5, [r7 + 2]
        LD      r6, [r7 + 4]
        ADDI    r7, 32
        RET     S3
        .endm

        .macro ABI_RETURN64
        MFS     r0, s7
        ST      r1, [r0 + 0]
        ST      r2, [r0 + 2]
        ST      r3, [r0 + 4]
        ST      r4, [r0 + 6]
        ABI_RETURN
        .endm
#endif

        .macro FUNCTION name
        .section .text.\name,"ax",@progbits
        .p2align 1
        .global \name
        .hidden \name
        .type \name,@function
\name:
#ifdef __RISCC_NANO__
        NANO_SAVE
#else
        ABI_SAVE
#endif
        .endm

/*
 * Low 64 bits of a 64-by-64 product.
 *
 * The multiplier is copied from its stack argument into fixed leaf scratch.
 * The loop stops when its remaining high bits are zero, which is particularly
 * useful for the 53-bit significands passed by the binary64 runtime. Mainline
 * keeps the intermediate carry in caller-saved s4 instead of stack scratch.
 */

        FUNCTION __muldi3
        /* i64 results use an sret pointer in r1; both inputs are on stack. */
#ifdef __RISCC_NANO__
        ST     r1, [r6 - 24]
        LD     r1, [r6 + 0]
        LD     r2, [r6 + 2]
        LD     r3, [r6 + 4]
        LD     r4, [r6 + 6]
#else
        MTS    s7, r1
        LD     r1, [r7 + 32]
        LD     r2, [r7 + 34]
        LD     r3, [r7 + 36]
        LD     r4, [r7 + 38]
#endif
#ifdef __RISCC_NANO__
        ST     r5, [r6 - 2]
        ST     r7, [r6 - 4]
#endif

        LDI     r0, 0
        ST     r0, [SP - 6]            /* result, low to high */
        ST     r0, [SP - 8]
        ST     r0, [SP - 10]
        ST     r0, [SP - 12]

        LD     r5, [SP + MUL_ARG0]
        ST     r5, [SP - 14]           /* multiplier, low to high */
        OR      r0, r0, r5
        LD     r5, [SP + MUL_ARG2]
        ST     r5, [SP - 16]
        OR      r0, r0, r5
        LD     r5, [SP + MUL_ARG4]
        ST     r5, [SP - 18]
        OR      r0, r0, r5
        LD     r5, [SP + MUL_ARG6]
        ST     r5, [SP - 20]
        OR      r0, r0, r5
        BEQZ    .Lmuldi_done

.Lmuldi_loop:
        LD     r0, [SP - 14]
        ANDI    r0, 1
        BEQZ    .Lmuldi_no_add

        LD     r5, [SP - 6]
        MOV     r0, r5
        ADD     r5, r5, r1
        SLTU    TMP, r5, r0
        ST     r5, [SP - 6]

        LD     r5, [SP - 8]
        MOV     r0, r5
        ADD     r5, r5, TMP
        SLTU    r0, r5, r0
#ifdef __RISCC_NANO__
        ST     r0, [r6 - 22]
#else
        MTS     s4, r0
#endif
        MOV     r0, r5
        ADD     r5, r5, r2
        SLTU    TMP, r5, r0
#ifdef __RISCC_NANO__
        LD     r0, [r6 - 22]
#else
        MFS     r0, s4
#endif
        OR      TMP, TMP, r0
        ST     r5, [SP - 8]

        LD     r5, [SP - 10]
        MOV     r0, r5
        ADD     r5, r5, TMP
        SLTU    r0, r5, r0
#ifdef __RISCC_NANO__
        ST     r0, [r6 - 22]
#else
        MTS     s4, r0
#endif
        MOV     r0, r5
        ADD     r5, r5, r3
        SLTU    TMP, r5, r0
#ifdef __RISCC_NANO__
        LD     r0, [r6 - 22]
#else
        MFS     r0, s4
#endif
        OR      TMP, TMP, r0
        ST     r5, [SP - 10]

        LD     r5, [SP - 12]
        ADD     r5, r5, TMP
        ADD     r5, r5, r4
        ST     r5, [SP - 12]

.Lmuldi_no_add:
#ifdef __RISCC_NANO__
        LUI     r0, 128
        SLTU    r0, r3, r0
        XORI    r0, 1
        ADD     r4, r4, r4
        OR      r4, r4, r0
        LUI     r0, 128
        SLTU    r0, r2, r0
        XORI    r0, 1
        ADD     r3, r3, r3
        OR      r3, r3, r0
        LUI     r0, 128
        SLTU    r0, r1, r0
        XORI    r0, 1
        ADD     r2, r2, r2
        OR      r2, r2, r0
        ADD     r1, r1, r1
#else
        FSL1    r4, r3
        FSL1    r3, r2
        FSL1    r2, r1
        ADD     r1, r1, r1
#endif

        /* Shift the saved multiplier right by one. */
        LD     r5, [SP - 14]
        LD     TMP, [SP - 16]
#ifdef __RISCC_NANO__
        MOV     r0, r7
        ANDI    r0, 1
        SRLI    r5, r5, 1
        BEQZ    .Lmuldi_shr0_done
        LUI     r0, 128
        OR      r5, r5, r0
.Lmuldi_shr0_done:
#else
        FSR1    r5, r6
#endif
        ST     r5, [SP - 14]

        LD     r5, [SP - 16]
        LD     TMP, [SP - 18]
#ifdef __RISCC_NANO__
        MOV     r0, r7
        ANDI    r0, 1
        SRLI    r5, r5, 1
        BEQZ    .Lmuldi_shr1_done
        LUI     r0, 128
        OR      r5, r5, r0
.Lmuldi_shr1_done:
#else
        FSR1    r5, r6
#endif
        ST     r5, [SP - 16]

        LD     r5, [SP - 18]
        LD     TMP, [SP - 20]
#ifdef __RISCC_NANO__
        MOV     r0, r7
        ANDI    r0, 1
        SRLI    r5, r5, 1
        BEQZ    .Lmuldi_shr2_done
        LUI     r0, 128
        OR      r5, r5, r0
.Lmuldi_shr2_done:
#else
        FSR1    r5, r6
#endif
        ST     r5, [SP - 18]

        LD     r5, [SP - 20]
        SRLI    r5, r5, 1
        ST     r5, [SP - 20]

        LD     r0, [SP - 14]
        LD     r5, [SP - 16]
        OR      r0, r0, r5
        LD     r5, [SP - 18]
        OR      r0, r0, r5
        LD     r5, [SP - 20]
        OR      r0, r0, r5
        BNEZ    .Lmuldi_loop

.Lmuldi_done:
        LD     r1, [SP - 6]
        LD     r2, [SP - 8]
        LD     r3, [SP - 10]
        LD     r4, [SP - 12]
#ifdef __RISCC_NANO__
        LD     r7, [r6 - 4]
        LD     r5, [r6 - 2]
        NANO_RETURN64
#else
        ABI_RETURN64
#endif
        .size __muldi3, . - __muldi3

        FUNCTION __mulhi3
#ifdef __RISCC_FULL__
        MUL     r1, r1, r2
        MUL_RETURN
#else
        LDI     r3, 0
        LDI     r4, 0
        MOV     r0, r2                  /* shifting multiplier */
.Lmulhi_loop:
        MOV     r2, r0
        ANDI    r2, 1
        SUB     r2, r4, r2
        AND     r2, r2, r1
        ADD     r3, r3, r2
        ADD     r1, r1, r1
        SRLI    r0, r0, 1
        BNEZ    .Lmulhi_loop
        MOV     r1, r3
        MUL_RETURN
#endif
        .size __mulhi3, . - __mulhi3

#ifdef __RISCC_FULL__
        FUNCTION __mulsi3
#ifdef __RISCC_NANO__
        LD      r3, [r6 + 0]
        LD      r4, [r6 + 2]
#else
        LD      r3, [r7 + 32]
        LD      r4, [r7 + 34]
#endif
#ifdef __RISCC_MULHU__
        /*
         * (a1:a0) * (b1:b0) modulo 2^32 is:
         *
         *   low  = (a0 * b0)[15:0]
         *   high = (a0 * b0)[31:16] + a0*b1 + a1*b0.
         *
         * Form the cross terms before MULHU overwrites r1 with the high half
         * of a0*b0. The common epilogue restores temporary r5/r6.
         */
        MUL     r5, r1, r4              /* a0*b1, low half */
        MUL     r6, r2, r3              /* a1*b0, low half */
        MULHU   r0, r1, r3              /* r0:p0lo, r1:p0hi */
        ADD     r2, r1, r5
        ADD     r2, r2, r6
        MOV     r1, r0
#else
        /* Cross terms contribute directly to result word one. */
        MUL     r5, r1, r4
        MUL     r6, r2, r3
        MTS     s7, r5
        MTS     s4, r6

        /*
         * Unsigned r1*r3 using four 8x8 products:
         *   p00 + (p01+p10)<<8 + p11<<16.
         * Each byte product fits completely in MUL's low half.
         */
        MOV     r5, r1
        ANDI    r1, 255
        SRLI    r5, r5, 8
        MOV     r6, r3
        ANDI    r3, 255
        SRLI    r6, r6, 8
        MUL     r0, r1, r3              /* p00 */
        MUL     r1, r1, r6              /* p01 */
        MUL     r2, r5, r3              /* p10 */
        MUL     r3, r5, r6              /* p11 */

        SRLI    r4, r1, 8
        ADD     r3, r3, r4
        SRLI    r4, r2, 8
        ADD     r3, r3, r4
        SRLI    r4, r0, 8
        MOV     r5, r1
        ANDI    r5, 255
        ADD     r4, r4, r5
        MOV     r5, r2
        ANDI    r5, 255
        ADD     r4, r4, r5
        SRLI    r5, r4, 8
        ADD     r2, r3, r5
        MFS     r5, s7
        ADD     r2, r2, r5
        MFS     r5, s4
        ADD     r2, r2, r5
        SLLI    r4, r4, 8
        ANDI    r0, 255
        OR      r1, r0, r4

#endif
        MUL_RETURN
        .size __mulsi3, . - __mulsi3
#else
        FUNCTION __mulsi3
#ifdef __RISCC_NANO__
        LD      r3, [r6 + 0]
        LD      r4, [r6 + 2]
#else
        LD      r3, [r7 + 32]
        LD      r4, [r7 + 34]
#endif
#ifdef __RISCC_NANO__
        ST     r5, [r6 - 2]
        ST     r7, [r6 - 4]
#endif
        LDI     r5, 0                   /* result low */
        LDI     TMP, 0                   /* result high */
        OR      r0, r3, r4
        BEQZ    .Lmulsi_done

.Lmulsi_loop:
        MOV     r0, r3
        ANDI    r0, 1
        BEQZ    .Lmulsi_no_add
        MOV     r0, r5
        ADD     r5, r5, r1
        SLTU    r0, r5, r0
        ADD     TMP, TMP, r2
        ADD     TMP, TMP, r0

.Lmulsi_no_add:
#ifdef __RISCC_NANO__
        LUI     r0, 128
        SLTU    r0, r1, r0
        XORI    r0, 1
        ADD     r2, r2, r2
        OR      r2, r2, r0
        ADD     r1, r1, r1

        MOV     r0, r4
        ANDI    r0, 1
        SRLI    r3, r3, 1
        BEQZ    .Lmulsi_no_shift_carry
        LUI     r0, 128
        OR      r3, r3, r0
.Lmulsi_no_shift_carry:
        SRLI    r4, r4, 1
#else
        FSL1    r2, r1
        ADD     r1, r1, r1
        FSR1    r3, r4
        SRLI    r4, r4, 1
#endif
        OR      r0, r3, r4
        BNEZ    .Lmulsi_loop

.Lmulsi_done:
        MOV     r1, r5
        MOV     r2, TMP
#ifdef __RISCC_NANO__
        LD     r7, [r6 - 4]
        LD     r5, [r6 - 2]
#endif
        MUL_RETURN
        .size __mulsi3, . - __mulsi3
#endif

#include "../builtins/widen_mul.inc"
