/* RC16 leaf integer products. Both i64 inputs are stack-passed; r1 is
 * the result pointer. Finish reading both operands before storing through it. */
#include "abi.inc"
#include "../builtins/widen_mul.inc"

        .macro FUNCTION name
        .section .text.\name,"ax",@progbits
        .p2align 1
        .global \name
        .hidden \name
        .type \name,@function
\name:
        .endm

        .macro SAVE
#ifdef __RISCC_NANO__
        ST      r7, [SP - 6]
#else
        MTS     s4, r6
#endif
        ST      r4, [SP - 2]
        ST      r5, [SP - 4]
        .endm

        .macro RESTORE
        LD      r4, [SP - 2]
        LD      r5, [SP - 4]
#ifdef __RISCC_NANO__
        LD      r7, [SP - 6]
        JMP     r7
#else
        MFS     r6, s4
        RET     S3
#endif
        .endm

        FUNCTION __mulhi3
#ifdef __RISCC_FULL__
        MUL     r1, r1, r2
#else
        LDI     r3, 0
        MOV     r0, r2
        BEQZ    .Lhi_done
.Lhi_loop:
        ANDI    r0, 1
        BEQZ    .Lhi_skip
        ADD     r3, r3, r1
.Lhi_skip:
        SRLI    r2, r2, 1
        ADD     r1, r1, r1
        MOV     r0, r2
        BNEZ    .Lhi_loop
.Lhi_done:
        MOV     r1, r3
#endif
#ifdef __RISCC_NANO__
        JMP     r7
#else
        RET     S3
#endif
        .size __mulhi3, . - __mulhi3

#if defined(__RISCC_FULL__) && !defined(__RISCC_MULLHU__)
        FUNCTION __mulsi3
        LD      r0, [r7 + 2]
        LD      r3, [r7 + 0]
        MUL     r0, r1, r0
        MUL     r2, r2, r3
        ADD     r0, r0, r2
        MTS     s4, r0
        MOV     r2, r3
        MTS     s2, r4
        MTS     s7, r5
        RISCC_HALF_PRODUCT SRLI
        MFS     r0, s4
        ADD     r2, r2, r0
        MFS     r5, s7
        MFS     r4, s2
        RET     S3
        .size __mulsi3, . - __mulsi3
#elif !defined(__RISCC_FULL__)
        FUNCTION __mulsi3
        SAVE
        LD      r3, [SP + 0]
        LD      r4, [SP + 2]
        LDI     r5, 0                   /* result low */
        LDI     TMP, 0                  /* result high */
        OR      r0, r3, r4
        BEQZ    .Lmulsi_done

.Lmulsi_loop:
        MOV     r0, r3
        ANDI    r0, 1
        BEQZ    .Lmulsi_no_add
        ADD     r5, r5, r1
        SLTU    r0, r5, r1
        ADD     TMP, TMP, r2
        ADD     TMP, TMP, r0

.Lmulsi_no_add:
#ifdef __RISCC_NANO__
        ADD     r0, r1, r1
        SLTU    r0, r0, r1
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
        RESTORE
        .size __mulsi3, . - __mulsi3
#endif

#if defined(__RISCC_MULLHU__) || (defined(__RISCC_FULL__) && !defined(__OPTIMIZE_SIZE__))
/* Columns 0..2 require six full products. Column 3 only needs the four
 * low halves. Keep columns 1..3 in r4:r6; never propagate past column 3. */
        .macro PRODUCT a, b
        LD      r1, [r7 + \a]
        LD      r2, [r7 + \b]
#ifdef __RISCC_MULLHU__
        MULLHU  r1, r2, r1
#else
        JALL    s7, .Lproduct
#endif
        .endm

        .macro COLUMN2 a, b
        PRODUCT \a, \b
        ADD     r5, r5, r1
        SLTU    r0, r5, r1
        ADD     r6, r6, r2
        ADD     r6, r6, r0
        .endm

        .macro COLUMN3 a, b
        LD      r1, [r7 + \a]
        LD      r2, [r7 + \b]
        MUL     r1, r1, r2
        ADD     r6, r6, r1
        .endm

        FUNCTION __muldi3
        ST      r1, [r7 - 2]
        ST      r4, [r7 - 4]
        ST      r5, [r7 - 6]
        ST      r6, [r7 - 8]
        PRODUCT 0, 8
        ST      r1, [r7 - 10]
        MOV     r4, r2
        PRODUCT 0, 10
        ADD     r4, r4, r1
        SLTU    r0, r4, r1
        /* A high product is at most 0xfffe, so adding one carry fits. */
        ADD     r5, r2, r0
        PRODUCT 2, 8
        ADD     r4, r4, r1
        SLTU    r0, r4, r1
        ADD     r2, r2, r0
        ADD     r5, r5, r2
        SLTU    r6, r5, r2
        COLUMN2 0, 12
        COLUMN2 2, 10
        COLUMN2 4, 8
        COLUMN3 0, 14
        COLUMN3 2, 12
        COLUMN3 4, 10
        COLUMN3 6, 8
        LD      r0, [r7 - 2]
        LD      r1, [r7 - 10]
        ST      r1, [r0 + 0]
        ST      r4, [r0 + 2]
        ST      r5, [r0 + 4]
        ST      r6, [r0 + 6]
        LD      r4, [r7 - 4]
        LD      r5, [r7 - 6]
        LD      r6, [r7 - 8]
        RET     S3
#ifndef __RISCC_MULLHU__
.Lproduct:
        MTS     s2, r4
        MTS     s4, r5
        RISCC_HALF_PRODUCT SRLI
        MFS     r5, s4
        MFS     r4, s2
        RET     S7
#endif
#else
/* Scan the multiplier from its most significant nonzero limb. Keep the
 * running product in registers; only a set bit requires loading the addend.
 * r5 counts bits remaining, TMP holds the left-aligned current limb. */
        FUNCTION __muldi3
        SAVE
        ST      r1, [SP - 8]
        LDI     r1, 0
        LDI     r2, 0
        LDI     r3, 0
        LDI     r4, 0
        LDI     r5, 64
        LD      r0, [SP + 14]
        BNEZ    .Lleading
        LDI     r5, 48
        LD      r0, [SP + 12]
        BNEZ    .Lleading
        LDI     r5, 32
        LD      r0, [SP + 10]
        BNEZ    .Lleading
        LDI     r5, 16
        LD      r0, [SP + 8]
        BEQZ    .Ldone
.Lleading:
        BLTZ    .Lfirst
        ADD     r0, r0, r0
        ADDI    r5, -1
        JMP8    .Lleading
.Lfirst:
        MOV     TMP, r0
        LD      r1, [SP + 0]
        LD      r2, [SP + 2]
        LD      r3, [SP + 4]
        LD      r4, [SP + 6]
.Lnext:
        ADDI    r5, -1
        MOV     r0, r5
        BEQZ    .Ldone
        ANDI    r0, 15
        BNEZ    .Lsame
        SRLI    r0, r5, 1
        SRLI    r0, r0, 1
        SRLI    r0, r0, 1
        ADDI    r0, 6
        LDX     TMP, [SP + r0]
        JMP8    .Ldouble
.Lsame:
        ADD     TMP, TMP, TMP
.Ldouble:
#ifdef __RISCC_NANO__
        .macro DOUBLE upper, lower
        ADD     r0, \lower, \lower
        SLTU    r0, r0, \lower
        ADD     \upper, \upper, \upper
        OR      \upper, \upper, r0
        .endm
        DOUBLE r4, r3
        DOUBLE r3, r2
        DOUBLE r2, r1
#else
        FSL1    r4, r3
        FSL1    r3, r2
        FSL1    r2, r1
#endif
        ADD     r1, r1, r1
        MOV     r0, TMP
        BGEZ    .Lnext
        ST      TMP, [SP - 10]
        ST      r5, [SP - 12]
        LD      TMP, [SP + 0]
        ADD     r1, r1, TMP
        SLTU    r0, r1, TMP
        .macro ADD_WITH_CARRY dst, offset
        ADD     \dst, \dst, r0
        SLTU    r5, \dst, r0
        LD      TMP, [SP + \offset]
        ADD     \dst, \dst, TMP
        SLTU    r0, \dst, TMP
        OR      r0, r0, r5
        .endm
        ADD_WITH_CARRY r2, 2
        ADD_WITH_CARRY r3, 4
        LD      TMP, [SP + 6]
        ADD     r4, r4, r0
        ADD     r4, r4, TMP
        LD      r5, [SP - 12]
        LD      TMP, [SP - 10]
        JMP8    .Lnext
.Ldone:
        LD      r0, [SP - 8]
        ST      r1, [r0 + 0]
        ST      r2, [r0 + 2]
        ST      r3, [r0 + 4]
        ST      r4, [r0 + 6]
        RESTORE
#endif
        .size __muldi3, . - __muldi3
