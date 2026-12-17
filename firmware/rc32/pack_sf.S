/* Pack an extended RC32 binary32 significand using round-to-nearest-even. */

        .section .text.__riscc_pack_sf,"ax",@progbits
        .p2align 1
        .global __riscc_pack_sf
        .hidden __riscc_pack_sf
        .type __riscc_pack_sf,@function
/* r1 = 24-bit significand plus GRS, r2 = sign, r3 = biased exponent. */
__riscc_pack_sf:
        /* Add the hidden bit into exponent - 1. Subnormals use a zero
         * base exponent; rounding into the next binade works either way. */
        ADDI    r3, -1
        LDI     r0, 254
        SLTU    r0, r3, r0
        BEQZ    .Lrange

.Lfinite:
#ifdef __RISCC_FULL__
        /* Bias by 3 + retained LSB: only odd ties round up. */
        SRLI    r0, r1, 3
        ANDI    r0, 1
        ADDI    r1, 3
        ADD     r1, r1, r0
        SRLI    r1, r1, 3
#else
        MOV     r0, r1
        ANDI    r0, 15
        CMPI    r0, 4
        BEQZ    .Lrounded
        ADDI    r1, 4

.Lrounded:
        .rept 3
        SRLI    r1, r1, 1
        .endr
#endif
#ifdef __RISCC_FULL__
#ifdef __RISCC_VSH__
        LDI     r0, 23
        SLL     r3, r0
#else
        SLLI    r3, r3, 8
        SLLI    r3, r3, 8
        SLLI    r3, r3, 7
#endif
#else
        MTS     s4, r1
        MOV     r1, r3
        MFS     r0, s3
        MTS     s7, r0
#ifdef __RISCC_SYS__
        .reloc  ., R_RISCC_RELAX_CALL, .Lpack_shl23_target
#endif
        LDPC    r0, .Lpack_shl23_target
        JALR    s3, r0
        MOV     r3, r1
        MFS     r1, s4
        MFS     r0, s7
        MTS     s3, r0
#endif
        ADD     r1, r1, r3
        OR      r1, r1, r2
        RET     S3

.Lrange:
        MOV     r0, r3
        BGEZ    .Linfinity
        CMPI    r3, -24             /* shift > 24: below half a subnormal ulp */
        BLTZ    .Lzero
#ifdef __RISCC_VSH__
        MOV     r0, r1
        SLL     r0, r3                 /* negative count selects discarded bits */
        MTS     s2, r0
        LDI     r0, 0
        SUB     r3, r0, r3
        SRL     r1, r3
        MFS     r3, s2
        SLTU    r3, r0, r3
#else
        MOV     r0, r3
        LDI     r3, 0
.Lunderflow_loop:
        OR      r3, r3, r1             /* bit zero collects every discarded bit */
        SRLI    r1, r1, 1
        ADDI    r0, 1
        BNEZ    .Lunderflow_loop
        ANDI    r3, 1
#endif
        OR      r1, r1, r3
        LDI     r3, 0
        JMP8    .Lfinite
.Lzero:
        MOV     r1, r2
        RET     S3

.Linfinity:
        LDPC    r1, .Lpack_infinity
        OR      r1, r1, r2
        RET     S3

        .size __riscc_pack_sf, . - __riscc_pack_sf

        .p2align 2
.Lpack_infinity:
        .long   0x7f800000
#ifndef __RISCC_FULL__
.Lpack_shl23_target:
#ifdef __RISCC_SYS__
        .long   call_target(__riscc_shlsi23)
#else
        .long   __riscc_shlsi23
#endif
#endif

#ifdef __OPTIMIZE_SIZE__
/* Private, four-byte-aligned words referenced only by relocatable LDPCs. */
        .reloc  .Lpack_infinity, R_RISCC_RELAX_LITERAL, .Lpack_infinity
#endif
