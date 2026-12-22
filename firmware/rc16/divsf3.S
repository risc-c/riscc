/*
 * Full IEEE-754 binary32 divide for the Min/Sys/Full profiles.
 *
 * Without MDU, normalized 24-bit significands feed a 26-round restoring
 * divide.  The MDU build instead uses two base-2^16 quotient digits.  Both
 * produce guard/round/sticky bits directly for the shared mainline packer.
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

        .macro DIV_ROUND
        FSL1    r2, r1
        ADD     r1, r1, r1
        FSL1    r4, r3
        ADD     r3, r3, r3

        /* The doubled remainder is below 2^25, so the high limbs' signed
         * difference gives both ordering and equality without overflow. */
        SUB     r0, r4, r6
        BLTZ    .Ldiv_keep\@
        BNEZ    .Ldiv_subtract\@
        SLTU    r0, r3, r5
        BNEZ    .Ldiv_keep\@
.Ldiv_subtract\@:
        SLTU    r0, r3, r5
        SUB     r3, r3, r5
        SUB     r4, r4, r6
        SUB     r4, r4, r0
        ORI     r1, 1
.Ldiv_keep\@:
        .endm

        .section .text.__divsf3,"ax",@progbits
        .p2align 1
        .global __divsf3
        .hidden __divsf3
        .type __divsf3,@function
__divsf3:
        ADDI    r7, -12
        ST      r4, [r7 + 0]
        LD      r3, [r7 + 12]           /* second operand */
        LD      r4, [r7 + 14]
        ST      r5, [r7 + 2]
        ST      r6, [r7 + 4]

        XOR     r0, r2, r4
        LUI     r5, 0x80
        AND     r0, r0, r5
        ST      r0, [r7 + 6]          /* result sign */

        EXTRACT_EXP r5, r2
        EXTRACT_EXP r6, r4

        /* IEEE NaN and infinity precedence. */
        LDI     r0, 255
        SUB     r0, r5, r0
        BNEZ    .Lcheck_right_special
        MOV     r0, r2
        ANDI    r0, 0x7f
        OR      r0, r0, r1
        BNEZ    .Lquiet_left
        LDI     r0, 255
        SUB     r0, r6, r0
        BNEZ    .Linfinity
        MOV     r0, r4
        ANDI    r0, 0x7f
        OR      r0, r0, r3
        BNEZ    .Lquiet_right
        JMP8    .Lqnan

.Lcheck_right_special:
        LDI     r0, 255
        SUB     r0, r6, r0
        BNEZ    .Lfinite
        MOV     r0, r4
        ANDI    r0, 0x7f
        OR      r0, r0, r3
        BNEZ    .Lquiet_right
        JMP8    .Lzero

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
        JMP8    .Lspecial_return
.Linfinity:
        LDI     r1, 0
        LDI16   r2, 0x7f80
        LD      r0, [r7 + 6]
        OR      r2, r2, r0
        JMP8    .Lspecial_return
.Lzero:
        LDI     r1, 0
        LD      r2, [r7 + 6]
.Lspecial_return:
        ABI_RETURN

.Lleft_denormal:
        OR      r0, r1, r2
        BNEZ    .Lleft_nonzero
        ADD     r0, r4, r4             /* denominator still has its raw exponent */
        OR      r0, r0, r3
        BEQZ    .Lqnan
        JMP8    .Lzero
.Lleft_nonzero:
        LDI     r5, 1
.Lnormalize_left:
        CMPI    r2, 64                 /* bit 6 becomes the hidden bit */
        FSL1    r2, r1
        ADD     r1, r1, r1
        ADDI    r5, -1
        BLTZ    .Lnormalize_left
        JMP8    .Lleft_ready
.Lright_denormal:
        OR      r0, r3, r4
        BEQZ    .Linfinity
        LDI     r6, 1
.Lnormalize_right:
        CMPI    r4, 64                 /* bit 6 becomes the hidden bit */
        FSL1    r4, r3
        ADD     r3, r3, r3
        ADDI    r6, -1
        BLTZ    .Lnormalize_right
        JMP8    .Lright_ready

.Lfinite:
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
        SUB     r5, r5, r6
        ADDI    r5, 127

        /* Select X in [divisor, 2*divisor) before saving the exponent. */
        SUB     r0, r2, r4
        BLTZ    .Lnumerator_less
        BNEZ    .Lselected
        SLTU    r0, r1, r3
        BEQZ    .Lselected
.Lnumerator_less:
        FSL1    r2, r1
        ADD     r1, r1, r1
        ADDI    r5, -1
.Lselected:
        ST      r5, [r7 + 8]
#ifdef __RISCC_MDU__
        /* (X << 34) / (divisor << 8) gives the desired 27 bits, with
         * a normalized high divisor limb and two zero dividend limbs. */
        SLLI    r5, r3, 8
        SLLI    r6, r4, 8
        SRLI    r0, r3, 8
        OR      r6, r6, r0

        /* The upper two dividend limbs are X << 2. */
        MOV     r4, r2
        FSL1    r4, r1
        ADD     r3, r1, r1
        FSL1    r4, r3
        ADD     r3, r3, r3              /* initial remainder = X << 2 */

        /* The two digits share one local helper; both appended limbs are zero. */
        JALL    s7, .Lmdu_div_digit
        MTS     s4, r2
        JALL    s7, .Lmdu_div_digit
        MOV     r1, r2
        MFS     r2, s4
#else
        MOV     r5, r3                 /* divisor low */
        MOV     r6, r4                 /* divisor high */
        MOV     r3, r1
        MOV     r4, r2
        SLTU    r0, r3, r5
        SUB     r3, r3, r5
        SUB     r4, r4, r6
        SUB     r4, r4, r0

        LDI     r1, 1
        LDI     r2, 0
.Ldivide:
        .rept 2
        DIV_ROUND
        .endr
        /* The leading one reaches bit 26 after thirteen pairs. */
        LUI     r0, 4
        AND     r0, r2, r0
        BEQZ    .Ldivide
#endif
        OR      r0, r3, r4
        BEQZ    .Lexact
        ORI     r1, 1
.Lexact:
        LD      r3, [r7 + 6]
        LD      r4, [r7 + 8]
        JUMP_PACK                      /* preserve the caller's link */

#ifdef __RISCC_MDU__
        /* Append a zero limb to remainder r4:r3 and divide by r6:r5.
         * Return q in r2. Subtract q*vlo from the estimate remainder
         * shifted by 16, then add the divisor back until nonnegative. */
.Lmdu_div_digit:
        SUB     r0, r4, r6
        BEQZ    .Lmdu_full_digit
        DIVREMU r4, r3, r6
        MOV     r2, r3
        MOV     r1, r3
        MULLHU  r3, r1, r5
        LDI     r0, 0
        SUB     r3, r0, r3
        SLTU    r0, r0, r3
        ADD     r1, r1, r0             /* high product plus low borrow */
        SLTU    r0, r4, r1
        SUB     r4, r4, r1
        BEQZ    .Lmdu_done
        JMP8    .Lmdu_correct
.Lmdu_full_digit:
        /* DIVREMU requires high < divisor. For equal high limbs, start
         * with q = 2^16 and a negative remainder (r3 - vlo) << 16. */
        SUB     r4, r3, r5
        LDI     r3, 0
        LDI     r2, 0
.Lmdu_correct:
        ADDI    r2, -1
        ADD     r3, r3, r5
        SLTU    r0, r3, r5
        ADD     r4, r4, r0             /* a carry out here also ends correction */
        SLTU    r0, r4, r0
        ADD     r4, r4, r6
        BNEZ    .Lmdu_done
        SLTU    r0, r4, r6
        BEQZ    .Lmdu_correct
.Lmdu_done:
        RET     s7
#endif
        .size __divsf3, . - __divsf3
