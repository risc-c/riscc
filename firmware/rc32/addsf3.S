/* Full IEEE-754 binary32 addition for RC32. */

        .macro RESTORE
#ifdef __RISCC_FULL__
        MFS     r4, s7
        MFS     r5, s4
#else
        LD      r4, [r7 + 0]
        LD      r5, [r7 + 4]
        ADDI    r7, 8
#endif
        .endm

        .section .text.__addsf3,"ax",@progbits
        .p2align 2
.Ladd_sign_mask:
        .long   0x80000000
.Ladd_fraction_mask:
        .long   0x007fffff
.Ladd_hidden:
        .long   0x00800000
.Ladd_quiet_bit:
        .long   0x00400000
.Ladd_qnan:
        .long   0x7fc00000
#ifndef __RISCC_FULL__
#ifdef __RISCC_SYS__
.Ladd_shr23_target_1:
        .long   call_target(__riscc_lshrsi23)
.Ladd_shr23_target_2:
        .long   call_target(__riscc_lshrsi23)
#else
.Ladd_shr23_target_1:
.Ladd_shr23_target_2:
        .long   __riscc_lshrsi23
#endif
#endif

        .p2align 1
        .global __addsf3
        .hidden __addsf3
        .type __addsf3,@function
__addsf3:
#ifdef __RISCC_FULL__
        MTS     s7, r4
        MTS     s4, r5
#else
        ADDI    r7, -8
        ST      r4, [r7 + 0]
        ST      r5, [r7 + 4]
        MTS     s2, r1
        MTS     s4, r2
        MFS     r0, s3
        MTS     s7, r0
#endif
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
        .reloc  ., R_RISCC_RELAX_CALL, .Ladd_shr23_target_1
#endif
        LDPC    r0, .Ladd_shr23_target_1
        JALR    s3, r0
        MOV     r3, r1
        ANDI    r3, 255
        MFS     r1, s4
#ifdef __RISCC_SYS__
        .reloc  ., R_RISCC_RELAX_CALL, .Ladd_shr23_target_2
#endif
        LDPC    r0, .Ladd_shr23_target_2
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
        BNEZ    .Ladd_check_right_special
        LDPC    r0, .Ladd_fraction_mask
        AND     r0, r1, r0
        BNEZ    .Ladd_quiet_left
        LDI     r0, 255
        SUB     r0, r4, r0
        BNEZ    .Ladd_return
        LDPC    r0, .Ladd_fraction_mask
        AND     r0, r2, r0
        BNEZ    .Ladd_quiet_right
        XOR     r0, r1, r2
        BLTZ    .Ladd_return_qnan
        JMP8    .Ladd_return

.Ladd_check_right_special:
        LDI     r0, 255
        SUB     r0, r4, r0
        BNEZ    .Ladd_finite
        LDPC    r0, .Ladd_fraction_mask
        AND     r0, r2, r0
        BNEZ    .Ladd_quiet_right
        MOV     r1, r2
        JMP8    .Ladd_return

.Ladd_quiet_left:
        LDPC    r0, .Ladd_quiet_bit
        OR      r1, r1, r0
        JMP8    .Ladd_return
.Ladd_quiet_right:
        MOV     r1, r2
        LDPC    r0, .Ladd_quiet_bit
        OR      r1, r1, r0
        JMP8    .Ladd_return
.Ladd_return_qnan:
        LDPC    r1, .Ladd_qnan
.Ladd_return:
        RESTORE
        RET     S3

.Ladd_finite:
        /* Double away the signs to order the raw magnitudes, including
         * subnormals. Only the larger operand supplies the result sign. */
        ADD     r5, r1, r1
        ADD     r0, r2, r2
        SLTU    r0, r5, r0
        BEQZ    .Ladd_ordered
        MOV     r0, r1
        MOV     r1, r2
        MOV     r2, r0
        MOV     r0, r3
        MOV     r3, r4
        MOV     r4, r0
.Ladd_ordered:
        /* A raw gap of 27 guarantees an effective gap of at least 26,
         * below even the half-ulp on the low side of a power of two. */
        SUB     r0, r3, r4
        CMPI    r0, 27
        BGEZ    .Ladd_return
        MOV     r0, r4
        BNEZ    .Ladd_unpack
        ADD     r0, r2, r2
        BNEZ    .Ladd_unpack
        ADD     r0, r1, r1
        BNEZ    .Ladd_return
        AND     r1, r1, r2             // both zero: AND their signs
        JMP8    .Ladd_return
.Ladd_unpack:
        XOR     r0, r1, r2
        MTS     s2, r0
        LDPC    r5, .Ladd_sign_mask
        LDPC    r0, .Ladd_fraction_mask
        AND     r5, r1, r5
        AND     r1, r1, r0
        AND     r2, r2, r0
        MOV     r0, r4
        BEQZ    .Ladd_subnormal
        LDPC    r0, .Ladd_hidden
        OR      r2, r2, r0
        OR      r1, r1, r0
        JMP8    .Ladd_right_ready
.Ladd_subnormal:
        LDI     r4, 1
        MOV     r0, r3
        BEQZ    .Ladd_both_subnormal
        LDPC    r0, .Ladd_hidden
        OR      r1, r1, r0
        JMP8    .Ladd_right_ready
.Ladd_both_subnormal:
        LDI     r3, 1
.Ladd_right_ready:
#ifdef __RISCC_FULL__
        SLLI    r1, r1, 3
#else
        .rept 3
        ADD     r1, r1, r1
        .endr
#endif
        SUB     r4, r3, r4
#ifdef __RISCC_VSH__
        SLLI    r2, r2, 3
        MOV     r0, r2
        SRL     r2, r4
        SLL     r2, r4
        SUB     r0, r0, r2             // bits discarded by alignment
        SRL     r2, r4
        BEQZ    .Ladd_aligned
        ORI     r2, 1
#else
        /* Fold the three GRS places into the alignment distance. */
        CMPI    r4, 3
        BEQZ    .Ladd_aligned
        BGEZ    .Ladd_shift_right
        ADDI    r0, 2
        BEQZ    .Ladd_left_two
        BGEZ    .Ladd_left_one
        ADD     r2, r2, r2
.Ladd_left_two:
        ADD     r2, r2, r2
.Ladd_left_one:
        ADD     r2, r2, r2
        JMP8    .Ladd_aligned
.Ladd_shift_right:
        LDI     r4, 0
.Ladd_align_loop:
        OR      r4, r4, r2
        SRLI    r2, r2, 1
        ADDI    r0, -1
        BNEZ    .Ladd_align_loop
        ANDI    r4, 1
        OR      r2, r2, r4
#endif
.Ladd_aligned:
        MFS     r0, s2
        BLTZ    .Ladd_subtract

        ADD     r1, r1, r2
        LDPC    r0, .Ladd_extended_overflow
        AND     r0, r1, r0
        BEQZ    .Ladd_pack
        MOV     r0, r1
        ANDI    r0, 1
        SRLI    r1, r1, 1
        OR      r1, r1, r0
        ADDI    r3, 1
        JMP8    .Ladd_pack

.Ladd_subtract:
        SUB     r1, r1, r2
        MOV     r0, r1
        BEQZ    .Ladd_return
        LDPC    r4, .Ladd_extended_hidden
.Ladd_normalize:
        AND     r0, r1, r4
        BNEZ    .Ladd_pack
        CMPI    r3, 1
        BEQZ    .Ladd_pack
        ADD     r1, r1, r1
        ADDI    r3, -1
        JMP8    .Ladd_normalize

.Ladd_pack:
        MOV     r2, r5
        RESTORE
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        .reloc  ., R_RISCC_RELAX_TAIL, .Ladd_pack_target
#endif
        LDPC    r0, .Ladd_pack_target
        JMP     r0
.Ladd_end:
        .size __addsf3, .Ladd_end - __addsf3

        .p2align 2
.Ladd_extended_hidden:
        .long   0x04000000
.Ladd_extended_overflow:
        .long   0x08000000
.Ladd_pack_target:
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        .long   call_target(__riscc_pack_sf)
#else
        .long   __riscc_pack_sf
#endif

#ifdef __OPTIMIZE_SIZE__
/* Private, four-byte-aligned words referenced only by relocatable LDPCs. */
        .reloc  .Ladd_sign_mask, R_RISCC_RELAX_LITERAL, .Ladd_sign_mask
        .reloc  .Ladd_fraction_mask, R_RISCC_RELAX_LITERAL, .Ladd_fraction_mask
        .reloc  .Ladd_hidden, R_RISCC_RELAX_LITERAL, .Ladd_hidden
        .reloc  .Ladd_quiet_bit, R_RISCC_RELAX_LITERAL, .Ladd_quiet_bit
        .reloc  .Ladd_qnan, R_RISCC_RELAX_LITERAL, .Ladd_qnan
        .reloc  .Ladd_extended_hidden, R_RISCC_RELAX_LITERAL, .Ladd_extended_hidden
        .reloc  .Ladd_extended_overflow, R_RISCC_RELAX_LITERAL, .Ladd_extended_overflow
#endif
