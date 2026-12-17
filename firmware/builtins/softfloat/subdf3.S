/* Subtraction passes the same by-value arguments and result as addition.
 * Toggle only the sign of the outgoing second argument, including for NaNs,
 * and forward the original return link instead of copying a second frame. */
        .section .text.__subdf3,"ax",@progbits
        .p2align 1
        .global __subdf3
        .type __subdf3,@function
__subdf3:
#ifdef __RISCC_RC32__
        // a is in r1:r2; b occupies the first eight stack bytes.
        MOV     r3, r7
        ADDI    r3, 7
        LDB     r0, [r3]
        XORI    r0, 128
        STB     r0, [r3]
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        .reloc  ., R_RISCC_RELAX_TAIL, .Ladd_target
#endif
        LDPC    r0, .Ladd_target
        JMP     r0
        .p2align 2
.Ladd_target:
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        .long   call_target(__adddf3)
#else
        .long   __adddf3
#endif
#else
#include "../../rc16/abi.inc"
        // Both doubles are on the stack; r1 holds the result pointer.
        LD      r0, [SP + 14]
        LUI     r2, 128
        XOR     r0, r0, r2
        ST      r0, [SP + 14]
#if defined(__RISCC_SYS__) || defined(__RISCC_FULL__)
        JMPL    __adddf3
#else
        LDI16   r0, __adddf3
        JMP     r0
#endif
#endif
        .size __subdf3, . - __subdf3
