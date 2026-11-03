/* RC32 64-bit shifts. The low and high words remain in r1:r2. */

        .macro RC32_FUNCTION name
        .section .text.\name,"ax",@progbits
        .p2align 1
        .global \name
        .hidden \name
        .type \name,@function
\name:
        .endm

        RC32_FUNCTION __ashldi3
        MOV     r0, r3
        BEQZ    .Lashldi_done
#if defined(__RISCC_FULL__) && defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)
        /* Move eight bits at a time when that amortizes the extra setup. */
        ADDI    r0, -8
        BLTZ    .Lashldi_short
        /* A whole-word shift discards the old high word. */
        ADDI    r0, -24
        BLTZ    .Lashldi_subword
        MOV     r2, r1
        LDI     r1, 0
        BEQZ    .Lashldi_done
        ADDI    r0, -8
        BLTZ    .Lashldi_short
        JMP8    .Lashldi_save
.Lashldi_subword:
        ADDI    r0, 24
.Lashldi_save:
        MTS     s2, r4
.Lashldi_byte:
        SRLI    r4, r1, 8
        SRLI    r4, r4, 8
        SRLI    r4, r4, 8
        SLLI    r2, r2, 8
        OR      r2, r2, r4
        SLLI    r1, r1, 8
        ADDI    r0, -8
        BGEZ    .Lashldi_byte
        ADDI    r0, 8
        MFS     r4, s2
        BEQZ    .Lashldi_done
        JMP8    .Lashldi_loop
.Lashldi_short:
        ADDI    r0, 8
#endif
.Lashldi_loop:
        FSL1    r2, r1
        ADD     r1, r1, r1
        ADDI    r0, -1
        BNEZ    .Lashldi_loop
.Lashldi_done:
        RET     S7
        .size __ashldi3, . - __ashldi3

        RC32_FUNCTION __lshrdi3
        MOV     r0, r3
        BEQZ    .Llshrdi_done
#if defined(__RISCC_FULL__) && defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)
        ADDI    r0, -8
        BLTZ    .Llshrdi_short
        ADDI    r0, -24
        BLTZ    .Llshrdi_subword
        MOV     r1, r2
        LDI     r2, 0
        BEQZ    .Llshrdi_done
        ADDI    r0, -8
        BLTZ    .Llshrdi_short
        JMP8    .Llshrdi_save
.Llshrdi_subword:
        ADDI    r0, 24
.Llshrdi_save:
        MTS     s2, r4
.Llshrdi_byte:
        SLLI    r4, r2, 8
        SLLI    r4, r4, 8
        SLLI    r4, r4, 8
        SRLI    r1, r1, 8
        OR      r1, r1, r4
        SRLI    r2, r2, 8
        ADDI    r0, -8
        BGEZ    .Llshrdi_byte
        ADDI    r0, 8
        MFS     r4, s2
        BEQZ    .Llshrdi_done
        JMP8    .Llshrdi_loop
.Llshrdi_short:
        ADDI    r0, 8
#endif
.Llshrdi_loop:
        FSR1    r1, r2
        SRLI    r2, r2, 1
        ADDI    r0, -1
        BNEZ    .Llshrdi_loop
.Llshrdi_done:
        RET     S7
        .size __lshrdi3, . - __lshrdi3

        RC32_FUNCTION __ashrdi3
        MOV     r0, r3
        BEQZ    .Lashrdi_done
#if defined(__RISCC_FULL__) && defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__)
        ADDI    r0, -8
        BLTZ    .Lashrdi_short
        ADDI    r0, -24
        BLTZ    .Lashrdi_subword
        MOV     r1, r2
        LDI     r3, 0
        SLT     r2, r2, r3
        SUB     r2, r3, r2
        BEQZ    .Lashrdi_done
        ADDI    r0, -8
        BLTZ    .Lashrdi_short
        JMP8    .Lashrdi_save
.Lashrdi_subword:
        ADDI    r0, 24
.Lashrdi_save:
        MTS     s2, r4
.Lashrdi_byte:
        SLLI    r4, r2, 8
        SLLI    r4, r4, 8
        SLLI    r4, r4, 8
        SRLI    r1, r1, 8
        OR      r1, r1, r4
        SRAI    r2, r2, 8
        ADDI    r0, -8
        BGEZ    .Lashrdi_byte
        ADDI    r0, 8
        MFS     r4, s2
        BEQZ    .Lashrdi_done
        JMP8    .Lashrdi_loop
.Lashrdi_short:
        ADDI    r0, 8
#endif
.Lashrdi_loop:
        FSR1    r1, r2
        SRAI    r2, r2, 1
        ADDI    r0, -1
        BNEZ    .Lashrdi_loop
.Lashrdi_done:
        RET     S7
        .size __ashrdi3, . - __ashrdi3
