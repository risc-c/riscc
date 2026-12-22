/*
 * Hot RC16 unsigned integer divide and remainder entry points.
 *
 * Native division aligns the divisor and visits only useful quotient bits.
 * Wider restoring loops use FSL1; Nano expands that operation locally.
 */

#include "../builtins/div_tail.inc"

#include "abi.inc"

#ifdef __RISCC_NANO__
#define DIV_REM_LO r3
#define DIV_REM_HI r4
#define DIV32_ARG0 0
#define DIV32_ARG2 2
#define DIV32_ARG4 4
#else
#define DIV_REM_LO r5
#define DIV_REM_HI r6
#define DIV32_ARG0 40
#define DIV32_ARG2 42
#define DIV32_ARG4 44
#endif

        // The unsigned leaves keep SP fixed. These slots do not overlap
        // the signed adapter's live link, mode or sign saves.
        .macro LEAF_SAVE
        ST      r4, [SP - 22]
        ST      r5, [SP - 2]
        ST      TMP, [SP - 4]
        .endm

        .macro LEAF_RETURN
        LD      TMP, [SP - 4]
        LD      r5, [SP - 2]
        LD      r4, [SP - 22]
#ifdef __RISCC_NANO__
        JMP     r7
#else
        RET     s3
#endif
        .endm

#ifdef __RISCC_NANO__
        .macro NANO_SAVE
        ST      r4, [r6 - 22]
        .endm

        .macro NANO_RETURN
        LD      r4, [r6 - 22]
        JMP     r7
        .endm

        /* Signed 32-bit adapters call an unsigned helper. Keep their r4
         * save outside the unsigned helper's fixed Nano scratch area. */
        .macro NANO_SIGNED_SAVE
        ST      r4, [r6 - 24]
        .endm

        .macro NANO_SIGNED_RETURN
        LD      r4, [r6 - 24]
        JMP     r7
        .endm
#endif

#ifndef __RISCC_NANO__
        .macro ABI_SAVE
        /*
         * The cores retain temporary values below r7 and signed adapters
         * call these unsigned entries.  Reserve that scratch area as part
         * of the ABI frame so a nested helper cannot overlap its caller.
         */
        ADDI    r7, -40
        ST      r4, [r7 + 10]
        ST      r5, [r7 + 12]
        ST      r6, [r7 + 14]
        .endm

        .macro ABI_RETURN
        LD      r4, [r7 + 10]
        LD      r5, [r7 + 12]
        LD      r6, [r7 + 14]
        ADDI    r7, 40
        RET     S3
        .endm
#endif

        .macro LEAF_RETURN64
#ifdef __RISCC_NANO__
        LD      r0, [r6 - 24]
#else
        MFS     r0, s4
#endif
        ST      r1, [r0 + 0]
        ST      r2, [r0 + 2]
        ST      r3, [r0 + 4]
        ST      r4, [r0 + 6]
        LEAF_RETURN
        .endm

        .macro SAVE_COUNT
#ifdef __RISCC_NANO__
        ST      r0, [r6 - 12]
#else
        MTS     s7, r0
#endif
        .endm

        .macro LOAD_DIVISOR32
        LD      r3, [SP + DIV32_ARG0]
        LD      r4, [SP + DIV32_ARG2]
        .endm

        .macro LOAD_DIVIDEND64
#ifdef __RISCC_NANO__
        ST      r1, [r6 - 24]
#else
        MTS     s4, r1
#endif
        LD      r1, [SP + 0]
        LD      r2, [SP + 2]
        LD      r3, [SP + 4]
        LD      r4, [SP + 6]
        .endm

        .macro NATIVE_FUNCTION name, save=1
        .section .text.\name,"ax",@progbits
        .p2align 1
        .global \name
        .hidden \name
        .type \name,@function
\name:
#ifndef __RISCC_MDU__
        .if \save
#ifdef __RISCC_NANO__
        NANO_SAVE
#else
        MTS     s2, r4
#endif
        .endif
#endif
        .endm

        .macro NATIVE_RETURN
#ifndef __RISCC_MDU__
#ifdef __RISCC_NANO__
        NANO_RETURN
#else
        MFS     r4, s2
        RET     s3
#endif
#else
        RET     s3
#endif
        .endm

        // R1 holds the remainder. For remainder alone, retain the original
        // divisor in R3 instead of building a quotient and saving R4.
        .macro DIVIDE_NATIVE remainder=0
        MOV     r0, r2
        .if !\remainder
        LDI     r4, 0
        .endif
        BEQZ    .Lnative_done\@
        SLTU    r0, r1, r2
        BNEZ    .Lnative_done\@
#ifdef __RISCC_NANO__
        LDI     r0, 1
        SUB     r0, r2, r0
#else
        CMPI    r2, 1
#endif
        BEQZ    .Lnative_one\@
        .if \remainder
        MOV     r3, r2
        SRLI    r0, r1, 1
        SLTU    r0, r0, r2
        BNEZ    .Lmod_subtract\@
.Lmod_align\@:
        ADD     r2, r2, r2
        SRLI    r0, r1, 1
        SLTU    r0, r0, r2
        BEQZ    .Lmod_align\@
        JMP8    .Lmod_subtract\@
.Lmod_loop\@:
        SRLI    r2, r2, 1
        SLTU    r0, r1, r2
        BNEZ    .Lmod_next\@
.Lmod_subtract\@:
        SUB     r1, r1, r2
.Lmod_next\@:
        SUB     r0, r2, r3
        BNEZ    .Lmod_loop\@
        .else
        SRLI    r4, r1, 1
        SLTU    r0, r4, r2
        LDI     r3, 1
        BNEZ    .Lnative_first\@
.Lnative_align\@:
        ADD     r2, r2, r2
        SLTU    r0, r4, r2
        ADD     r3, r3, r3
        BEQZ    .Lnative_align\@
.Lnative_first\@:
        MOV     r4, r3
        JMP8    .Lnative_subtract\@
.Lnative_loop\@:
        SRLI    r2, r2, 1
        SLTU    r0, r1, r2
        BNEZ    .Lnative_next\@
        OR      r4, r4, r3
.Lnative_subtract\@:
        SUB     r1, r1, r2
.Lnative_next\@:
        SRLI    r3, r3, 1
        MOV     r0, r3
        BNEZ    .Lnative_loop\@
        .endif
        JMP8    .Lnative_done\@
.Lnative_one\@:
        .if !\remainder
        MOV     r4, r1
        .endif
        LDI     r1, 0
.Lnative_done\@:
        .endm

        .macro SHIFT_IN high, low
#ifdef __RISCC_NANO__
        MOV     r0, \low
        ADD     \high, \high, \high
        BGEZ    .Lshift_done\@
        ADDI    \high, 1
.Lshift_done\@:
#else
        FSL1    \high, \low
#endif
        .endm

        NATIVE_FUNCTION __udivhi3
#ifdef __RISCC_MDU__
        MOV     r0, r2
        BEQZ    .Ludiv_mdu_zero
        LDI     r3, 0
        DIVREMU r3, r1, r2
        NATIVE_RETURN
.Ludiv_mdu_zero:
        LDI     r1, 0
#else
        DIVIDE_NATIVE
        MOV     r1, r4
#endif
        NATIVE_RETURN
        .size __udivhi3, . - __udivhi3

        NATIVE_FUNCTION __umodhi3, 0
#ifdef __RISCC_MDU__
        MOV     r0, r2
        BEQZ    .Lumod_mdu_done
        LDI     r3, 0
        DIVREMU r3, r1, r2
        MOV     r1, r3
.Lumod_mdu_done:
#else
        DIVIDE_NATIVE 1
#endif
#ifdef __RISCC_NANO__
        JMP     r7
#else
        RET     s3
#endif
        .size __umodhi3, . - __umodhi3

        NATIVE_FUNCTION __udivmodhi4
#ifdef __RISCC_NANO__
        ST      r3, [r6 - 4]
#else
        MTS     s4, r3
#endif
#ifdef __RISCC_MDU__
        MOV     r0, r2
        BEQZ    .Ludivmodhi_mdu_zero
        LDI     r3, 0
        DIVREMU r3, r1, r2
        JMP8    .Ludivmodhi_mdu_store
.Ludivmodhi_mdu_zero:
        MOV     r3, r1
        LDI     r1, 0
.Ludivmodhi_mdu_store:
        MFS     r0, s4
        BEQZ    .Ludivmodhi_mdu_done
        ST      r3, [r0 + 0]
.Ludivmodhi_mdu_done:
#else
        DIVIDE_NATIVE
#ifdef __RISCC_NANO__
        LD      r0, [r6 - 4]
#else
        MFS     r0, s4
#endif
        BEQZ    .Ludivmodhi_no_store
        ST      r1, [r0 + 0]
.Ludivmodhi_no_store:
        MOV     r1, r4
#endif
        NATIVE_RETURN
        .size __udivmodhi4, . - __udivmodhi4

        // A native quotient/remainder pair fits the normal 32-bit return ABI.
        NATIVE_FUNCTION __riscc_udivmodhi
#ifdef __RISCC_MDU__
        MOV     r0, r2
        BEQZ    .Lnative_pair_zero
        LDI     r3, 0
        DIVREMU r3, r1, r2
        MOV     r2, r3
        NATIVE_RETURN
.Lnative_pair_zero:
        MOV     r2, r1
        LDI     r1, 0
#else
        DIVIDE_NATIVE
        MOV     r2, r1
        MOV     r1, r4
#endif
        NATIVE_RETURN
        .size __riscc_udivmodhi, . - __riscc_udivmodhi

/*
 * Shared unsigned 32-bit quotient/remainder core.
 *
 * The three public entries select quotient, remainder, or quotient plus a
 * stored remainder. They share one restoring loop. Size builds put the
 * quotient and remainder wrappers in independently discardable sections.
 * RC16 Sys/Full JMPL reaches the entire address space without clobbering R0,
 * so all three wrappers can share the mode save.
 *
 * Mainline keeps the 64-bit combined quotient/remainder state in GPRs and
 * uses the S-register cache for saved state and loop control.  Nano stores
 * the divisor and loop state below the unchanged incoming SP, leaving its
 * link in r7 untouched.
 */


        .section .text.__udivsi3,"ax",@progbits
        .p2align 1
        .global __udivsi3
        .hidden __udivsi3
        .type __udivsi3,@function
__udivsi3:
        LDI     r0, 0                   /* return quotient */
#ifdef RISCC_SPLIT_DIV_SECTIONS
        JMPL    .Ludivsi_entry
        .size __udivsi3, . - __udivsi3
        .section .text.__umodsi3,"ax",@progbits
        .p2align 1
#else
        JMP8    .Ludivsi_entry
#endif

        .global __umodsi3
        .hidden __umodsi3
        .type __umodsi3,@function
__umodsi3:
        LDI     r0, 1                   /* return remainder */
#ifdef RISCC_SPLIT_DIV_SECTIONS
        JMPL    .Ludivsi_entry
        .size __umodsi3, . - __umodsi3
        .section .text.__udivmodsi4,"ax",@progbits
        .p2align 1
#else
        JMP8    .Ludivsi_entry
#endif

        .global __udivmodsi4
        .hidden __udivmodsi4
        .type __udivmodsi4,@function
__udivmodsi4:
        LDI     r0, 2                   /* quotient and stored remainder */

.Ludivsi_entry:
        /* The mode is in R0. Neither frame setup nor the divisor
         * loads disturb it. Only the combined exit needs the third slot. */
#ifdef __RISCC_NANO__
        NANO_SAVE
        ST      r5, [r6 - 2]
#else
        LEAF_SAVE
#endif
        LD      r3, [SP + 0]
        LD      r4, [SP + 2]
#ifdef __RISCC_NANO__
        ST     r0, [r6 - 4]            /* result selection */
        ST     r3, [r6 - 8]            /* divisor low */
        ST     r4, [r6 - 10]           /* divisor high */
#else
        MTS     s2, r0                  /* result selection */
#endif

        MOV     r0, r4
        BNEZ    .Ludivsi_wide
        MOV     r0, r3
        BEQZ    .Ludivsi_trial
        ADDI    r0, -1
#ifdef __RISCC_MDU__
        LDI     r5, 0
        LDI     r6, 0
        BEQZ    .Ludivsi_done
        SLTU    r0, r2, r3
        BEQZ    .Ludivsi_high_divide
        MOV     r5, r2
        LDI     r2, 0
        JMP8    .Ludivsi_low_divide
.Ludivsi_high_divide:
        DIVREMU r5, r2, r3
.Ludivsi_low_divide:
        DIVREMU r5, r1, r3
        JMP8    .Ludivsi_done
#else
        BEQZ    .Ludivsi_clear
        SLTU    r0, r2, r3
        BEQZ    .Ludivsi_full
        MOV     r0, r2
        BNEZ    .Ludivsi_low_word
        SRLI    r0, r1, 1
        SLTU    r0, r0, r3
        BEQZ    .Ludivsi_low_word
#endif
.Ludivsi_trial:
        // R0 is zero for d=0, otherwise the successful SLTU result.
        MOV     DIV_REM_LO, r1
        MOV     DIV_REM_HI, r2
        LDI     r1, 0
        LDI     r2, 0
        BEQZ    .Ludivsi_done
        SAVE_COUNT
        JMP8    .Ludivsi_compare
#ifndef __RISCC_MDU__
.Ludivsi_full:
#if defined(__OPTIMIZE__) && !defined(__OPTIMIZE_SIZE__) && \
    (defined(__RISCC_SYS__) || defined(__RISCC_FULL__))
        // If d fits in 15 bits, 2 * remainder + input also fits in a word.
        // Use the spare high remainder register as the loop counter.
        MOV     r0, r3
        BLTZ    .Ludivsi_full_wide
        LDI     r5, 0
        LDI     r6, 32
.Ludivsi_narrow_loop:
        FSL1    r5, r2
        FSL1    r2, r1
        ADD     r1, r1, r1
        SLTU    r0, r5, r3
        BNEZ    .Ludivsi_narrow_keep
        SUB     r5, r5, r3
        ADDI    r1, 1
.Ludivsi_narrow_keep:
        ADDI    r6, -1
        MOV     r0, r6
        BNEZ    .Ludivsi_narrow_loop
        JMP8    .Ludivsi_done
.Ludivsi_full_wide:
#endif
        LDI     r0, 32
.Ludivsi_clear:
        LDI     DIV_REM_LO, 0
        JMP8    .Ludivsi_count
#endif
.Ludivsi_wide:
        // If floor(n/2) < d, a single unshifted trial gives q=0 or 1.
        SRLI    r0, r2, 1
        SLTU    r0, r0, r4
        BNEZ    .Ludivsi_trial
.Ludivsi_low_word:
        MOV     DIV_REM_LO, r2
        MOV     r2, r1
        LDI     r1, 0
        LDI     r0, 16
#ifndef __RISCC_MDU__
.Ludivsi_count:
#endif
        LDI     DIV_REM_HI, 0
#ifndef __RISCC_MDU__
        BEQZ    .Ludivsi_done          // divisor one: quotient remains n
#endif
        SAVE_COUNT
.Ludivsi_loop:
#ifdef __RISCC_NANO__
        SHIFT_IN r4, r3
        SHIFT_IN r3, r2
        SHIFT_IN r2, r1
        ADD     r1, r1, r1
.Ludivsi_compare:
        LD      r5, [r6 - 10]
        SLTU    r0, r4, r5
        BNEZ    .Ludivsi_keep
        SUB     r0, r4, r5
        LD      r5, [r6 - 8]
        BNEZ    .Ludivsi_subtract
        SLTU    r0, r3, r5
        BNEZ    .Ludivsi_keep
.Ludivsi_subtract:
        SLTU    r0, r3, r5
        SUB     r3, r3, r5
        LD      r5, [r6 - 10]
        SUB     r4, r4, r5
        SUB     r4, r4, r0
#else
        FSL1    r6, r5
        FSL1    r5, r2
        FSL1    r2, r1
        ADD     r1, r1, r1

.Ludivsi_compare:
        SLTU    r0, r6, r4
        BNEZ    .Ludivsi_keep
        SUB     r0, r6, r4
        BNEZ    .Ludivsi_subtract
        SLTU    r0, r5, r3
        BNEZ    .Ludivsi_keep

.Ludivsi_subtract:
        SLTU    r0, r5, r3
        SUB     r5, r5, r3
        SUB     r6, r6, r4
        SUB     r6, r6, r0
#endif
        ADDI    r1, 1                   /* quotient bit */

.Ludivsi_keep:
#ifdef __RISCC_NANO__
        LD     r0, [r6 - 12]
        ADDI    r0, -1
        ST     r0, [r6 - 12]
#else
        MFS     r0, s7
        ADDI    r0, -1
        MTS     s7, r0
#endif
        BNEZ    .Ludivsi_loop

.Ludivsi_done:
#ifdef __RISCC_NANO__
        LD      r0, [r6 - 4]
#else
        MFS     r0, s2
#endif
        ADDI    r0, -1
        BEQZ    .Ludivsi_remainder
        BLTZ    .Ludivsi_return
        LD      r0, [SP + 4]
        BEQZ    .Ludivsi_return
        ST      DIV_REM_LO, [r0 + 0]
        ST      DIV_REM_HI, [r0 + 2]
        JMP8    .Ludivsi_return
.Ludivsi_remainder:
        MOV     r1, DIV_REM_LO
        MOV     r2, DIV_REM_HI
.Ludivsi_return:
#ifdef __RISCC_NANO__
        LD      r5, [r6 - 2]
        NANO_RETURN
#else
        LEAF_RETURN
#endif
#ifndef RISCC_SPLIT_DIV_SECTIONS
        .size __udivsi3, . - __udivsi3
        .size __umodsi3, . - __umodsi3
#endif
        .size __udivmodsi4, . - __udivmodsi4

/*
 * Signed 32-bit adapters.
 *
 * These live in a separate archive section, so unsigned-only programs do not
 * pay for sign handling.  They use fixed scratch below the unchanged incoming
 * SP and call the shared unsigned loop with magnitude operands.
 */

        .macro NEGATE32 low, high, scratch
        LDI     r0, 0
        SLTU    \scratch, r0, \low
        SUB     \low, r0, \low
        SUB     \high, r0, \high
        SUB     \high, \high, \scratch
        .endm

        .macro CALL_UNSIGNED name
#ifdef __RISCC_NANO__
        LDI16   r0, \name
        JALR    r7, r0
#elif defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        JALL    s3, \name
#else
        LDI16   r0, \name
        JALR    s3, r0
#endif
        .endm

        .section .text.__divsi3,"ax",@progbits
        .p2align 1
        .global __divsi3
        .hidden __divsi3
        .type __divsi3,@function
__divsi3:
        LDI     r0, 0                   /* signed quotient */
        JMP8    .Ldivsi_entry

        .global __modsi3
        .hidden __modsi3
        .type __modsi3,@function
__modsi3:
        LDI     r0, 1                   /* signed remainder */
        JMP8    .Ldivsi_entry

        .global __divmodsi4
        .hidden __divmodsi4
        .type __divmodsi4,@function
__divmodsi4:
        LDI     r0, 2                   /* signed quotient and remainder */

.Ldivsi_entry:
#ifdef __RISCC_NANO__
        NANO_SIGNED_SAVE
#else
        ABI_SAVE
#endif
        LOAD_DIVISOR32
        ST     r0, [SP - 20]           /* result selection */
#ifdef __RISCC_NANO__
        ST     r5, [SP - 18]
        ST     r7, [r6 - 14]           /* incoming link */
#else
        MFS     r0, s3
        ST     r0, [r7 - 14]           /* incoming link */
#endif

        // The unsigned helpers preserve r5. Keep the signs there while
        // taking magnitudes: bit 0 negates the quotient, bit 1 the remainder.
        LDI     r5, 0
        MOV     r0, r2
        BGEZ    .Ldivsi_denominator_sign
        NEGATE32 r1, r2, TMP
        LDI     r5, 3
.Ldivsi_denominator_sign:
        MOV     r0, r4
        BGEZ    .Ldivsi_call
        NEGATE32 r3, r4, TMP
        XORI    r5, 1

.Ldivsi_call:
        ST      r3, [SP + 0]
        ST      r4, [SP + 2]
        LD     r0, [SP - 20]
        ADDI    r0, -1
        BEQZ    .Ldivsi_call_remainder
        BLTZ    .Ldivsi_call_quotient
#ifndef __RISCC_NANO__
        LD      r0, [r7 + DIV32_ARG4]
        ST      r0, [r7 + 4]
#endif
        CALL_UNSIGNED __udivmodsi4
        JMP8    .Ldivsi_fix_stored_remainder
.Ldivsi_call_remainder:
        CALL_UNSIGNED __umodsi3
        JMP8    .Ldivsi_fix_remainder
.Ldivsi_call_quotient:
        CALL_UNSIGNED __udivsi3
        JMP8    .Ldivsi_fix_quotient

.Ldivsi_fix_stored_remainder:
        MOV     r0, r5
        ANDI    r0, 2
        BEQZ    .Ldivsi_fix_quotient
        LD     r0, [SP + DIV32_ARG4]
        BEQZ    .Ldivsi_fix_quotient
        LD     r3, [r0 + 0]
        LD     r4, [r0 + 2]
        NEGATE32 r3, r4, TMP
        LD     r0, [SP + DIV32_ARG4]
        ST     r3, [r0 + 0]
        ST     r4, [r0 + 2]
        JMP8    .Ldivsi_fix_quotient

.Ldivsi_fix_remainder:
        MOV     r0, r5
        ANDI    r0, 2
        BEQZ    .Ldivsi_return
        JMP8    .Ldivsi_negate

.Ldivsi_fix_quotient:
        MOV     r0, r5
        ANDI    r0, 1
        BEQZ    .Ldivsi_return
.Ldivsi_negate:
        NEGATE32 r1, r2, r5

.Ldivsi_return:
#ifdef __RISCC_NANO__
        LD     r5, [SP - 18]
        LD     r7, [r6 - 14]
        NANO_SIGNED_RETURN
#else
        LD     r0, [r7 - 14]
        MTS     s3, r0
        ABI_RETURN
#endif
        .size __divsi3, . - __divsi3
        .size __modsi3, . - __modsi3
        .size __divmodsi4, . - __divmodsi4

/*
 * Shared unsigned 64-bit quotient/remainder core.
 *
 * Both operands are stack arguments. R1 holds the hidden result pointer.
 * Use negative offsets for the restoring state and preserve Nano's link.
 */

        .macro SAVE_COUNT64
#ifdef __RISCC_NANO__
        ST      r0, [r6 - 18]
#else
        MTS     s7, r0
#endif
        .endm

        .section .text.__udivdi3,"ax",@progbits
        .p2align 1
        .global __udivdi3
        .hidden __udivdi3
        .type __udivdi3,@function
__udivdi3:
        LDI     r0, 0
#ifdef RISCC_SPLIT_DIV_SECTIONS
        JMPL    .Ludivdi_entry
        .size __udivdi3, . - __udivdi3
        .section .text.__umoddi3,"ax",@progbits
        .p2align 1
#else
        JMP8    .Ludivdi_entry
#endif

        .global __umoddi3
        .hidden __umoddi3
        .type __umoddi3,@function
__umoddi3:
        LDI     r0, 1
#ifdef RISCC_SPLIT_DIV_SECTIONS
        JMPL    .Ludivdi_entry
        .size __umoddi3, . - __umoddi3
        .section .text.__udivmoddi4,"ax",@progbits
        .p2align 1
#else
        JMP8    .Ludivdi_entry
#endif

        .global __udivmoddi4
        .hidden __udivmoddi4
        .type __udivmoddi4,@function
__udivmoddi4:
        LDI     r0, 2
.Ludivdi_entry:
        LEAF_SAVE
        ST      r0, [SP - 6]
        LOAD_DIVIDEND64

        // A nonzero upper half limits the quotient to 32 bits. When
        // n/2 < d is clear from the top limb, try just the units bit.
        LD      TMP, [SP + 14]
        SRLI    r0, r4, 1
        SLTU    r0, r0, TMP
        BNEZ    .Ludivdi_trial
        LDI     r5, 0
        LD      r0, [SP + 12]
        OR      r0, r0, TMP
        BNEZ    .Ludivdi_half
        LD      TMP, [SP + 10]
        MOV     r0, TMP
        BNEZ    .Ludivdi_check_half
        LD      r0, [SP + 8]
        BEQZ    .Ludivdi_trial
        ADDI    r0, -1
#ifdef __RISCC_MDU__
        BEQZ    .Ludivdi_small_remainder
        ADDI    r0, 1
        // Each DIVREMU leaves a remainder strictly below the single-limb d.
        DIVREMU r5, r4, r0
        DIVREMU r5, r3, r0
        DIVREMU r5, r2, r0
        DIVREMU r5, r1, r0
        LDI     r0, 0
        JMP8    .Ludivdi_small_remainder
#else
        BEQZ    .Ludivdi_clear
#endif
.Ludivdi_check_half:
        // Skip the high 32 quotient bits if (r4:r3) < (d1:d0).
        SLTU    r0, r4, TMP
        BNEZ    .Ludivdi_half
        SUB     r0, r4, TMP
        BNEZ    .Ludivdi_full
        LD      TMP, [SP + 8]
        SLTU    r0, r3, TMP
        BNEZ    .Ludivdi_half
.Ludivdi_full:
        LDI     r0, 64
#ifndef __RISCC_MDU__
.Ludivdi_clear:
#else
.Ludivdi_small_remainder:
#endif
        ST      r5, [SP - 10]
#ifdef __RISCC_MDU__
        LDI     r5, 0
#endif
        ST      r5, [SP - 12]
        JMP8    .Ludivdi_count

.Ludivdi_trial:
        ST      r1, [SP - 10]
        ST      r2, [SP - 12]
        ST      r3, [SP - 14]
        ST      r4, [SP - 16]
        LDI     r1, 0
        LDI     r2, 0
        LDI     r3, 0
        LDI     r4, 0
        BEQZ    .Ludivdi_done          // zero divisor: q=0, r=n
        SAVE_COUNT64
        JMP8    .Ludivdi_compare

.Ludivdi_half:
        ST      r3, [SP - 10]
        ST      r4, [SP - 12]
        MOV     r4, r2
        MOV     r3, r1
        LDI     r1, 0
        LDI     r2, 0
        LDI     r0, 32
.Ludivdi_count:
        ST      r5, [SP - 14]
        ST      r5, [SP - 16]
        BEQZ    .Ludivdi_done          // divisor one or hardware result
        SAVE_COUNT64

.Ludivdi_loop:
        // Alternate registers so each remainder limb is loaded only once.
        LD      r5, [SP - 16]
        LD      TMP, [SP - 14]
        SHIFT_IN r5, TMP
        ST      r5, [SP - 16]
        LD      r5, [SP - 12]
        SHIFT_IN TMP, r5
        ST      TMP, [SP - 14]
        LD      TMP, [SP - 10]
        SHIFT_IN r5, TMP
        ST      r5, [SP - 12]
        SHIFT_IN TMP, r4
        ST      TMP, [SP - 10]

        SHIFT_IN r4, r3
        SHIFT_IN r3, r2
        SHIFT_IN r2, r1
        ADD     r1, r1, r1

.Ludivdi_compare:
        LD     r5, [SP - 16]
        LD     TMP, [SP + 14]
        SUB     r0, r5, TMP
        BNEZ    .Ludivdi_unequal

        LD     r5, [SP - 14]
        LD     TMP, [SP + 12]
        SUB     r0, r5, TMP
        BNEZ    .Ludivdi_unequal

        LD     r5, [SP - 12]
        LD     TMP, [SP + 10]
        SUB     r0, r5, TMP
        BNEZ    .Ludivdi_unequal

        LD     r5, [SP - 10]
        LD     TMP, [SP + 8]
.Ludivdi_unequal:
        // Only the first unequal limb (or the final limb) needs ordering.
        SLTU    r0, r5, TMP
        BNEZ    .Ludivdi_keep

        /* Low word has no incoming borrow. */
        LD     r5, [SP - 10]
        LD     r0, [SP + 8]
        SLTU    TMP, r5, r0
        SUB     r5, r5, r0
        ST     r5, [SP - 10]

        // If subtracting the incoming borrow wrapped zero to 0xffff,
        // the outgoing borrow is already one regardless of this divisor limb.
        LD      r5, [SP - 12]
        SLTU    r0, r5, TMP
        SUB     r5, r5, TMP
        LD      TMP, [SP + 10]
        BNEZ    .Ludivdi_borrow1
        SLTU    r0, r5, TMP
.Ludivdi_borrow1:
        SUB     r5, r5, TMP
        ST      r5, [SP - 12]

        LD      r5, [SP - 14]
        MOV     TMP, r5
        SUB     r5, r5, r0
        SLTU    r0, TMP, r5
        LD      TMP, [SP + 12]
        BNEZ    .Ludivdi_borrow2
        SLTU    r0, r5, TMP
.Ludivdi_borrow2:
        SUB     r5, r5, TMP
        ST      r5, [SP - 14]

        // No outgoing borrow is needed above the most significant limb.
        LD      r5, [SP - 16]
        SUB     r5, r5, r0
        LD      TMP, [SP + 14]
        SUB     r5, r5, TMP
        ST      r5, [SP - 16]

        ADDI    r1, 1                   /* quotient bit */

.Ludivdi_keep:
#ifdef __RISCC_NANO__
        LD     r0, [r6 - 18]
        ADDI    r0, -1
        ST     r0, [r6 - 18]
#else
        MFS     r0, s7
        ADDI    r0, -1
        MTS     s7, r0
#endif
        BNEZ    .Ludivdi_loop

.Ludivdi_done:
        LD     r0, [SP - 6]
        ADDI    r0, -1
        BEQZ    .Ludivdi_remainder
        BLTZ    .Ludivdi_return

        LD     r0, [SP + 16]
        BEQZ    .Ludivdi_return
        LD     r5, [SP - 10]
        ST     r5, [r0 + 0]
        LD     r5, [SP - 12]
        ST     r5, [r0 + 2]
        LD     r5, [SP - 14]
        ST     r5, [r0 + 4]
        LD     r5, [SP - 16]
        ST     r5, [r0 + 6]
        JMP8    .Ludivdi_return

.Ludivdi_remainder:
        LD     r1, [SP - 10]
        LD     r2, [SP - 12]
        LD     r3, [SP - 14]
        LD     r4, [SP - 16]

.Ludivdi_return:
        LEAF_RETURN64
#ifndef RISCC_SPLIT_DIV_SECTIONS
        .size __udivdi3, . - __udivdi3
        .size __umoddi3, . - __umoddi3
#endif
        .size __udivmoddi4, . - __udivmoddi4
