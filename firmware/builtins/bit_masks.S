/* Shared byte masks for bounded native shifts of a single set bit. */

        .section .rodata.__riscc_bitmask_l8,"a",@progbits
        .global __riscc_bitmask_l8
        .hidden __riscc_bitmask_l8
        .type __riscc_bitmask_l8,@object
__riscc_bitmask_l8:
        .byte 1, 2, 4, 8, 16, 32, 64, 128
        .size __riscc_bitmask_l8, . - __riscc_bitmask_l8

        .section .rodata.__riscc_bitmask_r8,"a",@progbits
        .global __riscc_bitmask_r8
        .hidden __riscc_bitmask_r8
        .type __riscc_bitmask_r8,@object
__riscc_bitmask_r8:
        .byte 128, 64, 32, 16, 8, 4, 2, 1
        .size __riscc_bitmask_r8, . - __riscc_bitmask_r8
