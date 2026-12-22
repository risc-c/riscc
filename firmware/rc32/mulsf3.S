/* Full IEEE-754 binary32 multiplication for RC32. */

        .macro RESTORE
#ifdef __RISCC_FULL__
        MFS     r4, s7
        MFS     r5, s4
#ifndef __RISCC_MULLHU__
        LD      r6, [r7 - 4]
#endif
#else
        LD      r4, [r7 + 0]
        LD      r5, [r7 + 4]
        LD      r6, [r7 + 8]
        ADDI    r7, 12
#endif
        .endm

        .section .text.__mulsf3,"ax",@progbits
        .p2align 2
.Lmul_sign_mask:
        .long   0x80000000
.Lmul_fraction_mask:
        .long   0x007fffff
.Lmul_hidden:
        .long   0x00800000
.Lmul_quiet_bit:
        .long   0x00400000
.Lmul_qnan:
        .long   0x7fc00000
.Lmul_infinity:
        .long   0x7f800000
#ifndef __RISCC_FULL__
#ifdef __RISCC_SYS__
.Lmul_shr23_target_1:
        .long   call_target(__riscc_lshrsi23)
.Lmul_shr23_target_2:
        .long   call_target(__riscc_lshrsi23)
#else
.Lmul_shr23_target_1:
.Lmul_shr23_target_2:
        .long   __riscc_lshrsi23
#endif
#endif

        .p2align 1
        .global __mulsf3
        .hidden __mulsf3
        .type __mulsf3,@function
__mulsf3:
#ifdef __RISCC_FULL__
        MTS     s7, r4
        MTS     s4, r5
#ifndef __RISCC_MULLHU__
        ST      r6, [r7 - 4]
#endif
#else
        ADDI    r7, -12
        ST      r4, [r7 + 0]
        ST      r5, [r7 + 4]
        ST      r6, [r7 + 8]
        MTS     s2, r1
        MTS     s4, r2
        MFS     r0, s3
        MTS     s7, r0
#endif

        LDPC    r3, .Lmul_sign_mask
        XOR     r0, r1, r2
        AND     r5, r0, r3

#ifdef __RISCC_FULL__
        SRLI    r3, r1, 8
        SRLI    r3, r3, 8
        SRLI    r3, r3, 7
        ANDI    r3, 255
        SRLI    r4, r2, 8
        SRLI    r4, r4, 8
        SRLI    r4, r4, 7
        ANDI    r4, 255
#else
#ifdef __RISCC_SYS__
        .reloc  ., R_RISCC_RELAX_CALL, .Lmul_shr23_target_1
#endif
        LDPC    r0, .Lmul_shr23_target_1
        JALR    s3, r0
        MOV     r3, r1
        ANDI    r3, 255
        MFS     r1, s4
#ifdef __RISCC_SYS__
        .reloc  ., R_RISCC_RELAX_CALL, .Lmul_shr23_target_2
#endif
        LDPC    r0, .Lmul_shr23_target_2
        JALR    s3, r0
        MOV     r4, r1
        ANDI    r4, 255
        MFS     r1, s2
        MFS     r2, s4
        MFS     r0, s7
        MTS     s3, r0
#endif

        LDI     r0, 255
        SUB     r0, r3, r0
        BNEZ    .Lmul_check_right_special
        LDPC    r0, .Lmul_fraction_mask
        AND     r0, r1, r0
        BNEZ    .Lmul_quiet_left
        LDI     r0, 255
        SUB     r0, r4, r0
        BNEZ    .Lmul_left_infinity
        LDPC    r0, .Lmul_fraction_mask
        AND     r0, r2, r0
        BNEZ    .Lmul_quiet_right
.Lmul_left_infinity:
        ADD     r0, r2, r2
        BEQZ    .Lmul_return_qnan
        JMP8    .Lmul_return_infinity

.Lmul_check_right_special:
        LDI     r0, 255
        SUB     r0, r4, r0
        BNEZ    .Lmul_finite
        LDPC    r0, .Lmul_fraction_mask
        AND     r0, r2, r0
        BNEZ    .Lmul_quiet_right
        ADD     r0, r1, r1
        BEQZ    .Lmul_return_qnan
        JMP8    .Lmul_return_infinity

.Lmul_quiet_left:
        LDPC    r0, .Lmul_quiet_bit
        OR      r1, r1, r0
        JMP8    .Lmul_return
.Lmul_quiet_right:
        MOV     r1, r2
        LDPC    r0, .Lmul_quiet_bit
        OR      r1, r1, r0
        JMP8    .Lmul_return
.Lmul_return_qnan:
        LDPC    r1, .Lmul_qnan
        JMP8    .Lmul_return
.Lmul_return_infinity:
        LDPC    r1, .Lmul_infinity
        OR      r1, r1, r5
.Lmul_return:
        RESTORE
        RET     S3

.Lmul_zero:
        MOV     r1, r5
        JMP8    .Lmul_return

        /* Only exponent-zero operands need zero tests and normalization. */
.Lmul_left_denormal:
        MOV     r0, r1
        BEQZ    .Lmul_zero
        LDI     r3, 1
.Lmul_normalize_left:
        ADD     r1, r1, r1
        LDPC    r0, .Lmul_hidden
        ADDI    r3, -1
        AND     r0, r1, r0
        BEQZ    .Lmul_normalize_left
        JMP8    .Lmul_left_ready
.Lmul_right_denormal:
        MOV     r0, r2
        BEQZ    .Lmul_zero
        LDI     r4, 1
.Lmul_normalize_right:
        ADD     r2, r2, r2
        LDPC    r0, .Lmul_hidden
        ADDI    r4, -1
        AND     r0, r2, r0
        BEQZ    .Lmul_normalize_right
        JMP8    .Lmul_right_ready

.Lmul_finite:
        LDPC    r0, .Lmul_fraction_mask
        AND     r1, r1, r0
        AND     r2, r2, r0
        MOV     r0, r3
        BEQZ    .Lmul_left_denormal
        LDPC    r0, .Lmul_hidden
        OR      r1, r1, r0
.Lmul_left_ready:
        MOV     r0, r4
        BEQZ    .Lmul_right_denormal
        LDPC    r0, .Lmul_hidden
        OR      r2, r2, r0
.Lmul_right_ready:
        ADD     r3, r3, r4
        ADDI    r3, -127

#ifdef __RISCC_MULLHU__
        /* Left-justify both significands: the exact product occupies bits
         * 63:16. Normalize to bit 62 before extracting 27 bits with sticky. */
        SLLI    r1, r1, 8
        SLLI    r2, r2, 8
        MULLHU  r4, r1, r2
        MOV     r0, r1
        BGEZ    .Lmul_extract
        FSR1    r4, r1
        SRLI    r1, r1, 1
        ADDI    r3, 1
.Lmul_extract:
        MOV     r0, r1
        ANDI    r0, 15
        OR      r0, r0, r4
        SRLI    r1, r1, 4
        MOV     r2, r5
        BEQZ    .Lmul_pack
        ORI     r1, 1
#else
        MTS     s2, r5                 // preserve result sign
#ifdef __RISCC_FULL__
        /* Base 2^12 limbs: P = hi*2^24 + mid*2^12 + lo. Fold the
         * carry from lo into mid; even the cross sum fits in 25 bits. */
        LDPC    r0, .Lmul_limb_mask
        AND     r4, r1, r0
        AND     r5, r2, r0
        SRLI    r1, r1, 8
        SRLI    r1, r1, 4
        SRLI    r2, r2, 8
        SRLI    r2, r2, 4
        MUL     r6, r4, r5
        MUL     r4, r4, r2
        MUL     r5, r5, r1
        MUL     r1, r1, r2
        ADD     r4, r4, r5
        AND     r0, r6, r0
        SRLI    r6, r6, 8
        SRLI    r6, r6, 4
        ADD     r4, r4, r6
        MOV     r5, r4
        ANDI    r5, 255
        OR      r0, r0, r5             // discarded low 20 bits
        SRLI    r4, r4, 8
        SLLI    r1, r1, 4
        ADD     r1, r1, r4             // P >> 20
        BEQZ    .Lmul_check_high
        ORI     r1, 1
.Lmul_check_high:
        LDPC    r0, .Lmul_bit27
        AND     r0, r1, r0
        BEQZ    .Lmul_normalized
        MOV     r0, r1
        ANDI    r0, 1
        SRLI    r1, r1, 1
        OR      r1, r1, r0
        ADDI    r3, 1
.Lmul_normalized:
#else
        LDI     r4, 0                  // multiplicand high
        LDI     r5, 0                  // product low
        LDI     r6, 0                  // product high
.Lmul_multiply_loop:
        MOV     r0, r2
        ANDI    r0, 1
        BEQZ    .Lmul_no_add
        ADD     r5, r5, r1
        SLTU    r0, r5, r1
        ADD     r6, r6, r4
        ADD     r6, r6, r0
.Lmul_no_add:
        FSL1    r4, r1
        ADD     r1, r1, r1
        SRLI    r2, r2, 1
        MOV     r0, r2
        BNEZ    .Lmul_multiply_loop

        LDPC    r0, .Lmul_bit47
        AND     r0, r6, r0
        BEQZ    .Lmul_product_bit46
        LDI     r0, 21
        ADDI    r3, 1
        JMP8    .Lmul_product_shift_ready
.Lmul_product_bit46:
        LDI     r0, 20
.Lmul_product_shift_ready:
        LDI     r2, 0                  // discarded-bit sticky
.Lmul_product_shift:
        OR      r2, r2, r5             // bit zero collects every discarded bit
        FSR1    r5, r6
        SRLI    r6, r6, 1
        ADDI    r0, -1
        BNEZ    .Lmul_product_shift
        ANDI    r2, 1
        OR      r1, r5, r2
#endif
        MFS     r2, s2
#endif

.Lmul_pack:
        RESTORE
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        .reloc  ., R_RISCC_RELAX_TAIL, .Lmul_pack_target
#endif
        LDPC    r0, .Lmul_pack_target
        JMP     r0
.Lmul_end:
        .size __mulsf3, .Lmul_end - __mulsf3

        .p2align 2
#ifndef __RISCC_MULLHU__
#ifdef __RISCC_FULL__
.Lmul_limb_mask:
        .long   0x00000fff
.Lmul_bit27:
        .long   0x08000000
#else
.Lmul_bit47:
        .long   0x00008000
#endif
#endif
.Lmul_pack_target:
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        .long   call_target(__riscc_pack_sf)
#else
        .long   __riscc_pack_sf
#endif

#ifdef __OPTIMIZE_SIZE__
/* Private, four-byte-aligned words referenced only by relocatable LDPCs. */
        .reloc  .Lmul_sign_mask, R_RISCC_RELAX_LITERAL, .Lmul_sign_mask
        .reloc  .Lmul_fraction_mask, R_RISCC_RELAX_LITERAL, .Lmul_fraction_mask
        .reloc  .Lmul_hidden, R_RISCC_RELAX_LITERAL, .Lmul_hidden
        .reloc  .Lmul_quiet_bit, R_RISCC_RELAX_LITERAL, .Lmul_quiet_bit
        .reloc  .Lmul_qnan, R_RISCC_RELAX_LITERAL, .Lmul_qnan
        .reloc  .Lmul_infinity, R_RISCC_RELAX_LITERAL, .Lmul_infinity
#ifndef __RISCC_MULLHU__
#ifdef __RISCC_FULL__
        .reloc  .Lmul_limb_mask, R_RISCC_RELAX_LITERAL, .Lmul_limb_mask
        .reloc  .Lmul_bit27, R_RISCC_RELAX_LITERAL, .Lmul_bit27
#else
        .reloc  .Lmul_bit47, R_RISCC_RELAX_LITERAL, .Lmul_bit47
#endif
#endif
#endif
