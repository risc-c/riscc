/*
 * Full IEEE-754 binary32 addition for the Min/Sys/Full profiles.
 *
 * The larger magnitude is kept in r2:r1 and the smaller in r4:r3.  Three
 * guard/round/sticky bits are carried through alignment and cancellation;
 * __riscc_pack_sf supplies gradual underflow and final rounding.
 */

        .macro EXTRACT_EXP reg, source
#ifndef __RISCC_FULL__
        SRLI    \reg, \source, 1
        .rept 6
        SRLI    \reg, \reg, 1
        .endr
#else
        SRLI    \reg, \source, 7
#endif
        .endm

        .macro JUMP_PACK
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        JMPL    __riscc_pack_sf
#else
        LDI16   r0, __riscc_pack_sf
        JMP     r0
#endif
        .endm

        .macro ABI_RETURN
        LD      r6, [r7 + 4]
        LD      r5, [r7 + 2]
        LD      r4, [r7 + 0]
        ADDI    r7, 46
        RET     S7
        .endm

        .section .text.__addsf3,"ax",@progbits
        .p2align 1
        .global __addsf3
        .hidden __addsf3
        .type __addsf3,@function
__addsf3:
        ADDI    r7, -46
        ST      r4, [r7 + 0]
        LD      r3, [r7 + 46]           /* second operand */
        LD      r4, [r7 + 48]
        ST      r5, [r7 + 2]
        ST      r6, [r7 + 4]

        EXTRACT_EXP r5, r2
        EXTRACT_EXP r6, r4
        ANDI    r5, 255
        ANDI    r6, 255

        /* NaNs and infinities preserve the C implementation's precedence. */
        LDI     r0, 255
        SUB     r0, r5, r0
        BNEZ    .Lcheck_right_special
        MOV     r0, r2
        ANDI    r0, 0x7f
        OR      r0, r0, r1
        BNEZ    .Lquiet_left
        LDI     r0, 255
        SUB     r0, r6, r0
        BNEZ    .Lspecial_return
        MOV     r0, r4
        ANDI    r0, 0x7f
        OR      r0, r0, r3
        BNEZ    .Lquiet_right
        XOR     r0, r2, r4
        BLTZ    .Lqnan
        JMP8    .Lspecial_return

.Lcheck_right_special:
        LDI     r0, 255
        SUB     r0, r6, r0
        BNEZ    .Lfinite
        MOV     r0, r4
        ANDI    r0, 0x7f
        OR      r0, r0, r3
        BNEZ    .Lquiet_right
        MOV     r1, r3
        MOV     r2, r4
        JMP8    .Lspecial_return

.Lquiet_left:
        ORI     r2, 0x40
        JMP8    .Lspecial_return
.Lquiet_right:
        MOV     r1, r3
        MOV     r2, r4
        ORI     r2, 0x40
        JMP8    .Lspecial_return
.Lqnan:
        LDI     r1, 0
        LDI16   r2, 0x7fc0
.Lspecial_return:
        ABI_RETURN

.Lleft_denormal:
        LDI     r5, 1
        JMP8    .Lleft_ready
.Lright_denormal:
        LDI     r6, 1
        JMP8    .Lright_ready

.Lfinite:
        /* Exact zeros retain the nonzero operand or IEEE signed-zero rule. */
        ADD     r0, r2, r2
        OR      r0, r0, r1
        BNEZ    .Lleft_nonzero
        ADD     r0, r4, r4
        OR      r0, r0, r3
        BNEZ    .Lreturn_right
        AND     r2, r2, r4
        JMP8    .Lspecial_return
.Lreturn_right:
        MOV     r1, r3
        MOV     r2, r4
        JMP8    .Lspecial_return
.Lleft_nonzero:
        ADD     r0, r4, r4
        OR      r0, r0, r3
        BEQZ    .Lspecial_return

        /* Keep the sign difference invariant when ordering the magnitudes.
         * Only the selected operand's sign is needed at pack time. */
        XOR     r0, r2, r4
        MTS     s2, r0
        MTS     s3, r2
        MTS     s4, r4

        /* Build significands and effective exponents. */
        ANDI    r2, 0x7f
        MOV     r0, r5
        BEQZ    .Lleft_denormal
        ORI     r2, 0x80
.Lleft_ready:
        ANDI    r4, 0x7f
        MOV     r0, r6
        BEQZ    .Lright_denormal
        ORI     r4, 0x80
.Lright_ready:

        /* Exponents and high significands fit in eight bits, so signed
         * differences order them without overflow. Low limbs need SLTU. */
        SUB     r0, r5, r6
        BLTZ    .Lswap
        BNEZ    .Lordered
        SUB     r0, r2, r4
        BLTZ    .Lswap
        BNEZ    .Lordered
        SLTU    r0, r1, r3
        BEQZ    .Lordered
.Lswap:
        MOV     r0, r1
        MOV     r1, r3
        MOV     r3, r0
        MOV     r0, r2
        MOV     r2, r4
        MOV     r4, r0
        MOV     r0, r5
        MOV     r5, r6
        MOV     r6, r0
        MFS     r0, s4
        MTS     s3, r0

.Lordered:
        /* Add GRS bits before aligning the smaller operand. */
        .rept 3
        FSL1    r2, r1
        ADD     r1, r1, r1
        FSL1    r4, r3
        ADD     r3, r3, r3
        .endr

        SUB     r6, r5, r6
        CMPI    r6, 32
        BLTZ    .Lalign_start
        LDI     r3, 1
        LDI     r4, 0
        JMP8    .Laligned
.Lalign_start:
        MOV     r0, r6
        BEQZ    .Laligned
        LDI     r6, 0
.Lalign_loop:
        OR      r6, r6, r3             /* bit zero collects every discarded bit */
        FSR1    r3, r4
        SRLI    r4, r4, 1
        ADDI    r0, -1
        BNEZ    .Lalign_loop
        ANDI    r6, 1
        OR      r3, r3, r6
.Laligned:

        MFS     r0, s2
        BLTZ    .Lsubtract

        ADD     r1, r1, r3
        SLTU    r0, r1, r3
        ADD     r2, r2, r4
        ADD     r2, r2, r0
        LUI     r6, 8
        AND     r0, r2, r6
        BEQZ    .Lpack
        MOV     r6, r1
        ANDI    r6, 1
        FSR1    r1, r2
        SRLI    r2, r2, 1
        OR      r1, r1, r6
        ADDI    r5, 1
        JMP8    .Lpack

.Lsubtract:
        SLTU    r0, r1, r3
        SUB     r1, r1, r3
        SUB     r2, r2, r4
        SUB     r2, r2, r0
        OR      r0, r1, r2
        BEQZ    .Lcancelled
.Lnormalize:
        LUI     r6, 4
        AND     r0, r2, r6
        BNEZ    .Lpack
        CMPI    r5, 1
        BEQZ    .Lpack
        FSL1    r2, r1
        ADD     r1, r1, r1
        ADDI    r5, -1
        JMP8    .Lnormalize

.Lcancelled:
        LDI     r1, 0
        LDI     r2, 0
        ABI_RETURN

.Lpack:
        MFS     r3, s3
        LUI     r0, 0x80
        AND     r3, r3, r0
        MOV     r4, r5
        JUMP_PACK                      /* preserve the caller's link */
        .size __addsf3, . - __addsf3
