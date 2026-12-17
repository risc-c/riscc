/*
 * Pack a mainline-profile binary32 result.
 *
 * Inputs:
 *   r2:r1 = significand with GRS in bits 2:0; normalized unless exponent = 1
 *   r3    = sign (0 or 0x8000)
 *   r4    = signed biased exponent
 * Result:
 *   r2:r1 = IEEE-754 binary32, round-to-nearest/ties-to-even
 *
 * Arithmetic entry points tail-call this helper, so S3 still contains their
 * caller's return address.  Keeping gradual underflow and rounding here avoids
 * duplicating the least common path in add, multiply, and divide. The
 * shared 12-byte frame saves r4-r6 at 0..4, sign/exponent at 6/8 for
 * mul/div, and a byte product at 10 for standard Full multiply.
 */

        .section .text.__riscc_pack_sf,"ax",@progbits
        .p2align 1
        .global __riscc_pack_sf
        .hidden __riscc_pack_sf
        .type __riscc_pack_sf,@function
__riscc_pack_sf:
        /* Add the hidden bit into exponent - 1. Subnormals use a zero
         * base exponent; rounding into the next binade works either way. */
        ADDI    r4, -1
        LDI     r0, 254
        SLTU    r0, r4, r0
        BEQZ    .Lrange

.Lfinite:
        /* Low nibbles 0..4 round down, including the even tie. */
        MOV     r0, r1
        ANDI    r0, 15
        CMPI    r0, 5
        BLTZ    .Lrounded
        MOV     r5, r1
        ADDI    r1, 4
        SLTU    r0, r1, r5
        ADD     r2, r2, r0

.Lrounded:
        /* Low result word: (extended >> 3). */
#ifndef __RISCC_FULL__
        .rept 3
        FSR1    r1, r2
        SRLI    r2, r2, 1
        .endr
#else
        SLLI    r5, r2, 8
        SLLI    r5, r5, 5
        SRLI    r1, r1, 3
        OR      r1, r1, r5
        SRLI    r2, r2, 3
#endif

        /* High result word: include the hidden bit and any rounding carry. */
#ifndef __RISCC_FULL__
        .rept 7
        ADD     r4, r4, r4
        .endr
#else
        SLLI    r4, r4, 7
#endif
        ADD     r2, r2, r4
        OR      r2, r2, r3

.Lreturn:
        LD      r6, [r7 + 4]
        LD      r5, [r7 + 2]
        LD      r4, [r7 + 0]
        ADDI    r7, 12
        RET     S3

.Lrange:
        MOV     r0, r4
        BGEZ    .Linfinity
        CMPI    r4, -24             /* shift > 24: below half a subnormal ulp */
        BLTZ    .Lzero
        MOV     r0, r4
        LDI     r4, 0
.Lunderflow_loop:
        OR      r4, r4, r1             /* bit zero collects every discarded bit */
        FSR1    r1, r2
        SRLI    r2, r2, 1
        ADDI    r0, 1
        BNEZ    .Lunderflow_loop
        ANDI    r4, 1
        OR      r1, r1, r4
        LDI     r4, 0
        JMP8    .Lfinite
.Lzero:
        LDI     r1, 0
        MOV     r2, r3
        JMP8    .Lreturn

.Linfinity:
        LDI     r1, 0
        LDI16   r2, 0x7f80
        OR      r2, r2, r3
        JMP8    .Lreturn

        .size __riscc_pack_sf, . - __riscc_pack_sf
