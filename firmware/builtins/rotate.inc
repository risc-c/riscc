/* Native-width rotate-left helpers shared by the RC16 and RC32 shift
 * builtins.  The compiler masks the incoming count to the native width. */

#ifndef __RISCC_NANO__

#include "compact_shift.inc"

#ifdef __RISCC_RC32__
#define RISCC_ROTL_NAME __riscc_rotlsi
#define RISCC_ROTL_FAST_NAME __riscc_rotlsi_fast
#define RISCC_ROTL_ALIGN 2
#ifdef __RISCC_FULL__
#define RISCC_ROTL_LAST 15
#else
#define RISCC_ROTL_LAST 31
#endif
#else
#define RISCC_ROTL_NAME __riscc_rotlhi
#define RISCC_ROTL_FAST_NAME __riscc_rotlhi_fast
#define RISCC_ROTL_ALIGN 1
#define RISCC_ROTL_LAST 15
#endif

        .section .text.RISCC_ROTL_NAME,"ax",@progbits
        .p2align RISCC_ROTL_ALIGN
        .global RISCC_ROTL_NAME
        .hidden RISCC_ROTL_NAME
        .type RISCC_ROTL_NAME,@function
RISCC_ROTL_NAME:
#if defined(__RISCC_RC32__) && defined(__RISCC_FULL__)
        // Rotate the upper count bit with wide immediate shifts, leaving
        // at most fifteen one-bit loop steps. RC16 keeps its smaller loop:
        // its shorter count range does not repay the extra dispatch on Wide.
        SRLI    r0, r2, 4
        BEQZ    .Lriscc_rotl_no_half
        SLLI    r0, r1, 8
        SLLI    r0, r0, 8
        SRLI    r1, r1, 8
        SRLI    r1, r1, 8
        OR      r1, r1, r0
        ANDI    r2, 15
.Lriscc_rotl_no_half:
#endif
        RISCC_PAIR_SHIFT FSL1, 1
        .size RISCC_ROTL_NAME, . - RISCC_ROTL_NAME

        .section .text.RISCC_ROTL_FAST_NAME,"ax",@progbits
        .p2align RISCC_ROTL_ALIGN
        .global RISCC_ROTL_FAST_NAME
        .hidden RISCC_ROTL_FAST_NAME
        .type RISCC_ROTL_FAST_NAME,@function
RISCC_ROTL_FAST_NAME:
#if defined(__RISCC_RC32__) && defined(__RISCC_FULL__)
        // Rotating by sixteen needs five wide-shift/OR instructions.
        // Handle that bit first, leaving a shorter 0..15-bit ladder. The
        // analogous RC16 split saves too few steps to pay for dispatch.
        MOV     r0, r2
        ANDI    r0, 16
        BEQZ    .Lriscc_rotl_fast_no_half
        SLLI    r0, r1, 8
        SLLI    r0, r0, 8
        SRLI    r1, r1, 8
        SRLI    r1, r1, 8
        OR      r1, r1, r0
.Lriscc_rotl_fast_no_half:
        ANDI    r2, 15
#endif
#ifdef __RISCC_RC32__
        LDPC    r0, .Lriscc_rotl_fast_literal
#else
        LDI16   r0, .Lriscc_rotl_fast_steps + RISCC_ROTL_LAST * 2
#endif
        ADD     r2, r2, r2
        SUB     r0, r0, r2
        JMP     r0
.Lriscc_rotl_fast_steps:
        .rept RISCC_ROTL_LAST
        FSL1    r1, r1
        .endr
        RET     S3
        .size RISCC_ROTL_FAST_NAME, . - RISCC_ROTL_FAST_NAME
#ifdef __RISCC_RC32__
        .p2align 2
.Lriscc_rotl_fast_literal:
        .long   .Lriscc_rotl_fast_steps + RISCC_ROTL_LAST * 2
#endif

#undef RISCC_ROTL_NAME
#undef RISCC_ROTL_FAST_NAME
#undef RISCC_ROTL_ALIGN
#undef RISCC_ROTL_LAST

#endif
