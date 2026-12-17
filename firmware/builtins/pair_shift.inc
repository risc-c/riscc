/* Double-word shifts: r1:r2 = low:high, r3 = count in [0, 2*XLEN).
 * Size builds use just the one-bit loop. In speed builds discard a whole
 * word first, then shift the remaining bits with the available hardware. */
#if defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)
#define WIDE_SPEED
#endif

        .macro WIDE_FUNCTION name
        .section .text.\name,"ax",@progbits
        .p2align 1
        .global \name
        .hidden \name
        .type \name,@function
\name:
        .endm

        .macro PAIR_SHIFT name, left, signed, right, immediate
        WIDE_FUNCTION \name
#ifdef __RISCC_NANO__
        ST      r4, [r6 - 2]
#endif
#if defined(WIDE_SPEED) && defined(__RISCC_FULL__) && !defined(__RISCC_VSH__)
        /* Bias the count for the byte loop, including its zero exit. */
        CMPI    r3, 8
        BLTZ    .Lbits\@
        ADDI    r0, 8 - __RISCC_XLEN__
#else
        MOV     r0, r3
        BEQZ    .Ldone\@
#ifdef WIDE_SPEED
        ADDI    r0, -__RISCC_XLEN__
#endif
#endif
#ifdef WIDE_SPEED
        BLTZ    .Lshort\@
        .if \left
        MOV     r2, r1
        LDI     r1, 0
        .else
        MOV     r1, r2
        .if \signed
#ifdef __RISCC_NANO__
        LUI     r4, 128
        SLTU    r2, r2, r4
        ADDI    r2, -1
#elif defined(__RISCC_VSH__)
        LDI     r0, __RISCC_XLEN__ - 1
        SRA     r2, r0
#else
        LDI     r3, 0
        SLT     r2, r2, r3
        SUB     r2, r3, r2
#endif
        .else
        LDI     r2, 0
        .endif
        .endif
#ifdef __RISCC_VSH__
        /* VSH masks the count, so exactly XLEN shifts by zero here. */
        .if \left
        SLL     r2, r3
        .else
        \right  r1, r3
        .endif
        RET     S3
.Lshort\@:
        /* Zero was excluded above. The opposite shift takes -n mod XLEN. */
        .if \left
        MOV     r0, r1
        SLL     r2, r3
        SLL     r1, r3
        XORI    r3, 255
        ADDI    r3, 1
        SRL     r0, r3
        OR      r2, r2, r0
        .else
        MOV     r0, r2
        SRL     r1, r3
        \right  r2, r3
        XORI    r3, 255
        ADDI    r3, 1
        SLL     r0, r3
        OR      r1, r1, r0
        .endif
#elif defined(__RISCC_FULL__)
        ADDI    r0, -8
        BLTZ    .Lbits\@
        JMP8    .Lbyte\@
.Lshort\@:
        ADDI    r0, __RISCC_XLEN__ - 8
.Lbyte\@:
        .if \left
        SRLI    r3, r1, 8
#ifdef __RISCC_RC32__
        SRLI    r3, r3, 8
        SRLI    r3, r3, 8
#endif
        SLLI    r2, r2, 8
        OR      r2, r2, r3
        SLLI    r1, r1, 8
        .else
        SLLI    r3, r2, 8
#ifdef __RISCC_RC32__
        SLLI    r3, r3, 8
        SLLI    r3, r3, 8
#endif
        SRLI    r1, r1, 8
        OR      r1, r1, r3
        \immediate r2, r2, 8
        .endif
        ADDI    r0, -8
#ifdef __RISCC_RC32__
        BGEZ    .Lbyte\@
#endif
.Lbits\@:
        ADDI    r0, 8
        BEQZ    .Ldone\@
#else
        BEQZ    .Ldone\@
        JMP8    .Lresidual\@
.Lshort\@:
        ADDI    r0, __RISCC_XLEN__
.Lresidual\@:
#ifdef __RISCC_NANO__
        MOV     r3, r0
#endif
#endif
#endif
#if !defined(WIDE_SPEED) || !defined(__RISCC_VSH__)
#ifdef __RISCC_NANO__
        .if !\left
        LUI     r4, 128
        .endif
.Lloop\@:
        .if \left
        MOV     r4, r1
        ADD     r1, r1, r1
        SLTU    r0, r1, r4
        ADD     r2, r2, r2
        OR      r2, r2, r0
        .else
        MOV     r0, r2
        ANDI    r0, 1
        SRLI    r1, r1, 1
        BEQZ    .Lnocarry\@
        OR      r1, r1, r4
.Lnocarry\@:
        \immediate r2, r2, 1
        .endif
        ADDI    r3, -1
        MOV     r0, r3
#else
.Lloop\@:
        .if \left
        FSL1    r2, r1
        ADD     r1, r1, r1
        .else
        FSR1    r1, r2
        \immediate r2, r2, 1
        .endif
        ADDI    r0, -1
#endif
        BNEZ    .Lloop\@
#endif
.Ldone\@:
#ifdef __RISCC_NANO__
        LD      r4, [r6 - 2]
        JMP     r7
#else
        RET     S3
#endif
        .size \name, . - \name
        .endm
