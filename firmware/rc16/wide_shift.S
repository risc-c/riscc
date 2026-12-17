#include "../builtins/pair_shift.inc"

        PAIR_SHIFT __ashlsi3, 1, 0, SRL, SRLI
        PAIR_SHIFT __lshrsi3, 0, 0, SRL, SRLI
        PAIR_SHIFT __ashrsi3, 0, 1, SRA, SRAI

/* Four-word shifts use r1:r4 for the limbs. Keep the hidden result pointer
 * separate until all inputs have been consumed. */
#ifdef __RISCC_NANO__
        .macro NANO_LEFT dst, src
        ADD     r0, \src, \src
        SLTU    r0, r0, \src
        ADD     \dst, \dst, \dst
        OR      \dst, \dst, r0
        .endm

        .macro NANO_RIGHT dst, src
        MOV     r0, \src
        ANDI    r0, 1
        SRLI    \dst, \dst, 1
        BEQZ    .Lnocarry\@
        OR      \dst, \dst, r5
.Lnocarry\@:
        .endm
#elif defined(__RISCC_VSH__) && defined(WIDE_SPEED)
        /* The adjacent source is still unshifted. r5 holds 16-count. */
        .macro INSERT_BITS dst, src, shift, opposite
        MOV     r6, \src
        \opposite r6, r5
        OR      \dst, \dst, r6
        \shift  \src, r0
        .endm
#endif

        .macro QUAD_SHIFT name, left, signed, right, immediate
        WIDE_FUNCTION \name
#ifdef __RISCC_NANO__
        ST      r4, [r6 - 2]
        ST      r5, [r6 - 4]
        ST      r1, [r6 - 6]
        LD      r1, [r6 + 0]
        LD      r2, [r6 + 2]
        LD      r3, [r6 + 4]
        LD      r4, [r6 + 6]
        LD      r0, [r6 + 8]
#else
        MTS     s2, r4
        MTS     s7, r1
        LD      r1, [r7 + 0]
        LD      r2, [r7 + 2]
        LD      r3, [r7 + 4]
        LD      r4, [r7 + 6]
        LD      r0, [r7 + 8]
#endif
        BEQZ    .Ldone\@
#ifdef WIDE_SPEED
        ADDI    r0, -16
        BLTZ    .Lbits\@
.Lword\@:
        .if \left
        MOV     r4, r3
        MOV     r3, r2
        MOV     r2, r1
        LDI     r1, 0
        .else
        MOV     r1, r2
        MOV     r2, r3
        MOV     r3, r4
        .if \signed
#ifdef __RISCC_NANO__
        LUI     r5, 128
        SLTU    r4, r4, r5
        ADDI    r4, -1
#elif defined(__RISCC_FULL__)
        SRAI    r4, r4, 8
        SRAI    r4, r4, 8
#else
        MTS     s4, r0
        LDI     r0, 0
        SLT     r4, r4, r0
        SUB     r4, r0, r4
        MFS     r0, s4
#endif
        .else
        LDI     r4, 0
        .endif
        .endif
        ADDI    r0, -16
        BGEZ    .Lword\@
.Lbits\@:
        ADDI    r0, 16
        BEQZ    .Ldone\@
#endif
#if defined(__RISCC_VSH__) && defined(WIDE_SPEED)
        MTS     s4, r5
        ST      r6, [r7 - 2]
        LDI     r5, 16
        SUB     r5, r5, r0
        .if \left
        SLL     r4, r0
        INSERT_BITS r4, r3, SLL, SRL
        INSERT_BITS r3, r2, SLL, SRL
        INSERT_BITS r2, r1, SLL, SRL
        .else
        SRL     r1, r0
        INSERT_BITS r1, r2, SRL, SLL
        INSERT_BITS r2, r3, SRL, SLL
        INSERT_BITS r3, r4, \right, SLL
        .endif
        LD      r6, [r7 - 2]
        MFS     r5, s4
#elif defined(__RISCC_NANO__)
        .if \left
        MOV     r5, r0
.Lloop\@:
        NANO_LEFT r4, r3
        NANO_LEFT r3, r2
        NANO_LEFT r2, r1
        ADD     r1, r1, r1
        ADDI    r5, -1
        MOV     r0, r5
        .else
        ST      r0, [r6 - 8]
        LUI     r5, 128
.Lloop\@:
        NANO_RIGHT r1, r2
        NANO_RIGHT r2, r3
        NANO_RIGHT r3, r4
        \immediate r4, r4, 1
        LD      r0, [r6 - 8]
        ADDI    r0, -1
        ST      r0, [r6 - 8]
        .endif
        BNEZ    .Lloop\@
#else
.Lloop\@:
        .if \left
        FSL1    r4, r3
        FSL1    r3, r2
        FSL1    r2, r1
        ADD     r1, r1, r1
        .else
        FSR1    r1, r2
        FSR1    r2, r3
        FSR1    r3, r4
        \immediate r4, r4, 1
        .endif
        ADDI    r0, -1
        BNEZ    .Lloop\@
#endif
.Ldone\@:
#ifdef __RISCC_NANO__
        LD      r0, [r6 - 6]
#else
        MFS     r0, s7
#endif
        ST      r1, [r0 + 0]
        ST      r2, [r0 + 2]
        ST      r3, [r0 + 4]
        ST      r4, [r0 + 6]
#ifdef __RISCC_NANO__
        LD      r5, [r6 - 4]
        LD      r4, [r6 - 2]
        JMP     r7
#else
        MFS     r4, s2
        RET     S3
#endif
        .size \name, . - \name
        .endm

        QUAD_SHIFT __ashldi3, 1, 0, SRL, SRLI
        QUAD_SHIFT __lshrdi3, 0, 0, SRL, SRLI
        QUAD_SHIFT __ashrdi3, 0, 1, SRA, SRAI
