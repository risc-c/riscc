/* Compact native shifts and rotates. Visit two bits per loop iteration,
 * then handle an odd trailing bit. r0/r1/r2 are caller-saved; S registers and
 * callee-saved GPRs are untouched. Counts are already within the word width.
 * Native shifts require Full's two-bit immediate form. Rotates use FSL1. */
#ifndef RISCC_COMPACT_SHIFT_INCLUDED
#define RISCC_COMPACT_SHIFT_INCLUDED

        .macro RISCC_PAIR_SHIFT step, funnel=0
        SRLI    r0, r2, 1
        BEQZ    .Lpair_odd\@
.Lpair_loop\@:
        .if \funnel
        \step   r1, r1
        \step   r1, r1
        .else
        \step   r1, r1, 2
        .endif
        ADDI    r0, -1
        BNEZ    .Lpair_loop\@
.Lpair_odd\@:
        MOV     r0, r2
        ANDI    r0, 1
        BEQZ    .Lpair_done\@
        .if \funnel
        \step   r1, r1
        .else
        \step   r1, r1, 1
        .endif
.Lpair_done\@:
        RET     S3
        .endm

#endif
