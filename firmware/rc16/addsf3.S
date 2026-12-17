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
        ANDI    \reg, 255
#else
        ADD     \reg, \source, \source
        SRLI    \reg, \reg, 8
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
        ADDI    r7, 12
        RET     S3
        .endm

        .section .text.__addsf3,"ax",@progbits
        .p2align 1
        .global __addsf3
        .hidden __addsf3
        .type __addsf3,@function
__addsf3:
        ADDI    r7, -12
        ST      r4, [r7 + 0]
        LD      r3, [r7 + 12]           /* second operand */
        LD      r4, [r7 + 14]
        ST      r5, [r7 + 2]
        ST      r6, [r7 + 4]

        EXTRACT_EXP r5, r2
        EXTRACT_EXP r6, r4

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
.Lreturn_right:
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
        OR      r0, r1, r2
        BNEZ    .Lleft_subnormal
        ADD     r0, r4, r4
        OR      r0, r0, r3
        BNEZ    .Lreturn_right
        MFS     r0, s7
        AND     r2, r4, r0             /* both zero: AND their signs */
        JMP8    .Lspecial_return
.Lleft_subnormal:
        LDI     r5, 1
        JMP8    .Lleft_ready
.Lright_denormal:
        OR      r0, r3, r4
        BEQZ    .Lreturn_larger
        LDI     r6, 1
        JMP8    .Lright_ready

.Lfinite:
        /* Keep the sign difference invariant when ordering the magnitudes.
         * Only the selected operand's sign is needed at pack time. */
        XOR     r0, r2, r4
        MTS     s2, r0
        MTS     s7, r2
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
        MTS     s7, r0

.Lordered:
        /* Even just below a power of two, a gap of 26 cannot round
         * away from the original larger operand. */
        SUB     r6, r5, r6
        CMPI    r6, 26
        BLTZ    .Lextend
.Lreturn_larger:
        MFS     r2, s7
        JMP8    .Lspecial_return
.Lextend:
        .rept 3
        FSL1    r2, r1
        ADD     r1, r1, r1
        .endr
        /* Fold the three GRS places into the alignment distance. */
        CMPI    r6, 3
        BEQZ    .Laligned
        BGEZ    .Lshift_right
        ADDI    r0, 2
        BEQZ    .Lleft_two
        BGEZ    .Lleft_one
        FSL1    r4, r3
        ADD     r3, r3, r3
.Lleft_two:
        FSL1    r4, r3
        ADD     r3, r3, r3
.Lleft_one:
        FSL1    r4, r3
        ADD     r3, r3, r3
        JMP8    .Laligned
.Lshift_right:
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
        BEQZ    .Lspecial_return       /* exact cancellation already left +0 */
        LUI     r6, 4
.Lnormalize:
        AND     r0, r2, r6
        BNEZ    .Lpack
        CMPI    r5, 1
        BEQZ    .Lpack
        FSL1    r2, r1
        ADD     r1, r1, r1
        ADDI    r5, -1
        JMP8    .Lnormalize

.Lpack:
        MFS     r3, s7
        LUI     r0, 0x80
        AND     r3, r3, r0
        MOV     r4, r5
        JUMP_PACK                      /* preserve the caller's link */
        .size __addsf3, . - __addsf3
