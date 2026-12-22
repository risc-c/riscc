/* RC32 low 64 bits of a 64-by-64 product. */

#include "../builtins/widen_mul.inc"

#if defined(__RISCC_FULL__) && !defined(__RISCC_MULLHU__) && \
    defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)
        .section .text.__muldi3,"ax",@progbits
        .p2align 1
        .global __muldi3
        .hidden __muldi3
        .type __muldi3,@function
__muldi3:
        /* Keep small multipliers cheap before the general partial products. */
        LD      r0, [r7 + 4]
        BNEZ    .Lmuldi_large
        LD      r0, [r7 + 0]
        BEQZ    .Lmuldi_zero
        ADDI    r0, -1
        BEQZ    .Lmuldi_one
        ADDI    r0, -1
        BEQZ    .Lmuldi_two
        ADDI    r0, -1
        BEQZ    .Lmuldi_three
.Lmuldi_large:
        LDPC    r0, .Lmuldi_target
        JMP     r0
.Lmuldi_zero:
        LDI     r1, 0
        LDI     r2, 0
.Lmuldi_one:
        RET     S3
.Lmuldi_two:
        FSL1    r2, r1
        ADD     r1, r1, r1
        RET     S3
.Lmuldi_three:
        MTS     s2, r2
        MOV     r3, r1
        FSL1    r2, r1
        ADD     r1, r1, r1
        ADD     r1, r1, r3
        SLTU    r0, r1, r3
        MFS     r3, s2
        ADD     r2, r2, r3
        ADD     r2, r2, r0
        RET     S3
        .p2align 2
.Lmuldi_target:
        .long   __riscc_muldi3_large
        .size __muldi3, . - __muldi3
#elif !defined(__RISCC_MULLHU__)
        .section .text.__muldi3,"ax",@progbits
        .p2align 1
        .global __muldi3
        .hidden __muldi3
        .type __muldi3,@function
__muldi3:
        /* The second i64 argument is stack-passed as low, high words. */
        MTS     s2, r4
        MTS     s7, r5
        MTS     s4, r6
        LD      r5, [r7 + 0]
        LD      r6, [r7 + 4]
        LDI     r3, 0
        LDI     r4, 0

        OR      r0, r5, r6
        BEQZ    .Lmuldi_done
.Lmuldi_loop:
        MOV     r0, r5
        ANDI    r0, 1
        BEQZ    .Lmuldi_no_add
        ADD     r3, r3, r1
        SLTU    r0, r3, r1
        ADD     r4, r4, r2
        ADD     r4, r4, r0
.Lmuldi_no_add:
        FSL1    r2, r1
        ADD     r1, r1, r1
        FSR1    r5, r6
        SRLI    r6, r6, 1
        OR      r0, r5, r6
        BNEZ    .Lmuldi_loop

.Lmuldi_done:
        MOV     r1, r3
        MOV     r2, r4
        MFS     r4, s2
        MFS     r5, s7
        MFS     r6, s4
        RET     S3
        .size __muldi3, . - __muldi3
#endif
