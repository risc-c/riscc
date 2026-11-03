/* Minimal Cortex-M entry point for the foreign Embench size fixture. */
        .syntax unified
        .thumb

        .section .vectors,"a",%progbits
        .word   __stack_top
        /* The ARM linker applies the Thumb bit to this function symbol. */
        .word   _start

        .section .text._start,"ax",%progbits
        .p2align 1
        .globl  _start
        .type   _start,%function
        .thumb_func
_start:
        ldr     r0, =__bss_start
        ldr     r1, =__bss_end
        movs    r2, #0
        cmp     r0, r1
        beq     2f
1:
        str     r2, [r0], #4
        cmp     r0, r1
        blo     1b
2:
        bl      main
3:
        b       3b
        .size _start, .-_start
        .ltorg
