        .section .text.__riscc_heap_limit,"ax",@progbits
        .p2align 1
        .weak __riscc_heap_limit
        .type __riscc_heap_limit,@function
__riscc_heap_limit:
#ifdef __RISCC_NANO__
        MOV r1, r6
        JMP r7
#else
        MOV r1, r7
        RET     S3
#endif
        .size __riscc_heap_limit, .-__riscc_heap_limit
