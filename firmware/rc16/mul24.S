/*
 * Full-profile unsigned 24x24 -> 48 significand multiply.
 *
 * With the optional mdu extension, three paired 16x16 products plus one
 * byte-sized low product form the result directly. Standard Full instead
 * decomposes the normalized significands into bytes and accumulates nine
 * low-half products.
 *
 * Arguments: r1:r2, r3:r4 (high limbs contain only eight significant bits)
 * Result:    r1:r2:r3
 * Private to __mulsf3, which saves r4-r6 and needs none of them back.
 * Link:      S2 (standard Full also uses the caller's scratch at SP+10)
 */

#ifdef __RISCC_FULL__
        .section .text.__riscc_umul24x24,"ax",@progbits
        .p2align 1
        .global __riscc_umul24x24
        .hidden __riscc_umul24x24
        .type __riscc_umul24x24,@function
__riscc_umul24x24:
#ifdef __RISCC_MULLHU__
        /* A = a1:a0, B = b1:b0. Fold each cross product into the
         * middle word as soon as its low half is available. The upper
         * eight-bit limbs make a1*b1 fit in one word. */
        MOV     r0, r1
        MULLHU  r5, r1, r3              /* a0*b0 */
        MULLHU  r6, r0, r4              /* a0*b1 */
        ADD     r1, r1, r6
        SLTU    r6, r1, r6
        ADD     r0, r0, r6

        MUL     r4, r2, r4              /* a1*b1 */
        MULLHU  r6, r2, r3              /* a1*b0 */
        ADD     r3, r0, r2
        ADD     r2, r1, r6
        SLTU    r1, r2, r6
        ADD     r3, r3, r4
        ADD     r3, r3, r1
        MOV     r1, r5
        RET     S2
#else
        /* Split A and B into bytes, low first: r1,r5,r2 and r3,r6,r4.
         * The inputs already have zero-extended top bytes. */
        SRLI    r5, r1, 8
        SRLI    r6, r3, 8
        ANDI    r1, 255
        ANDI    r3, 255

        /* Carry the high byte of a0*b0 into column one. Adding a0*b1
         * still fits in 16 bits (255*255 + 254); only a1*b0 can carry. */
        MUL     r0, r1, r3
        MTS     s7, r0
        SRLI    r0, r0, 8
        MTS     s4, r0
        MUL     r0, r1, r6
        MUL     r1, r1, r4              /* a0*b2 */
        ST      r1, [r7 + 10]           /* leave S2 free for the link */
        MFS     r1, s4
        ADD     r0, r0, r1
        MUL     r1, r5, r3
        MUL     r3, r2, r3              /* a2*b0 */
        ADD     r0, r0, r1
        SLTU    r1, r0, r1
        SLLI    r1, r1, 8
        MTS     s4, r3
        SRLI    r3, r0, 8
        OR      r3, r3, r1              /* carry into column two */
        SLLI    r0, r0, 8
        MFS     r1, s7
        ANDI    r1, 255
        OR      r1, r1, r0
        MTS     s7, r1                  /* result low */

        /* Accumulate column two and its carries. The first addition
         * fits: the incoming carry is at most 509. */
        MFS     r0, s4
        ADD     r3, r3, r0
        LD      r1, [r7 + 10]
        ADD     r3, r3, r1
        SLTU    r1, r3, r1
        MUL     r0, r5, r6
        ADD     r3, r3, r0
        SLTU    r0, r3, r0
        ADD     r1, r1, r0

        /* The two column-three products start at bit 24. */
        MUL     r5, r5, r4
        MUL     r6, r2, r6
        MUL     r4, r2, r4              /* column four */
        ADD     r5, r5, r6
        SLTU    r6, r5, r6
        SLLI    r6, r6, 8
        ADD     r4, r4, r1
        SLLI    r0, r5, 8
        ADD     r2, r3, r0
        SLTU    r0, r2, r0
        SRLI    r5, r5, 8
        OR      r5, r5, r6
        ADD     r3, r4, r0
        ADD     r3, r3, r5
        MFS     r1, s7
        RET     S2
#endif
        .size __riscc_umul24x24, . - __riscc_umul24x24
#endif
