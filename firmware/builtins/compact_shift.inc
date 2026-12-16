/* Compact native shifts and rotates. Visit two bits per loop iteration,
 * then handle an odd trailing bit. r0/r1/r2 are caller-saved; S registers and
 * callee-saved GPRs are untouched. Counts are already within the word width.
 * Native shifts require Full's two-bit immediate form. Rotates use FSL1. */
#ifndef RISCC_COMPACT_SHIFT_INCLUDED
#define RISCC_COMPACT_SHIFT_INCLUDED

        .macro RISCC_PAIR_SHIFT step, funnel=0
        CMPI    r2, 2
        BLTZ    .Lpair_odd\@
.Lpair_loop\@:
        .if \funnel
        \step   r1, r1
        \step   r1, r1
        .else
        \step   r1, r1, 2
        .endif
        ADDI    r0, -2
        BGEZ    .Lpair_loop\@
.Lpair_odd\@:
        /* The exhausted count is -2 for even counts, -1 for odd. */
        ADDI    r0, 1
        BNEZ    .Lpair_done\@
        .if \funnel
        \step   r1, r1
        .else
        \step   r1, r1, 1
        .endif
.Lpair_done\@:
        RET     S3
        .endm

#endif
