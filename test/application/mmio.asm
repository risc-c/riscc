; No stack: exercise every word up to the end of the RC32 low RAM window.
.text
.global start
start:
        JMP8    main
        .p2align 2
low:    .long   0x0000ffe0
value:  .long   0xa5a51234
pass:   .long   0x600d

main:
        LDPC    r1, low
        LDPC    r2, value
        LDI     r3, 8
fill:
        ST      r2, [r1+0]
        ADDI    r1, 4
        ADDI    r3, -1
        CMPI    r3, 0
        BNEZ    fill

        ; Low RAM writes must neither finish the test nor raise the test IRQ.
        LDI     r4, 0
        ADDI    r4, -12
        LD      r5, [r4+0]
        CMPI    r5, 0
        BNEZ    fail
        ST      r2, [r4+0]
        LD      r5, [r4+0]
        CMPI    r5, 1
        BNEZ    fail

        ; Write UART, timer, IRQ mask, LEDs and marker, then check low RAM.
        ADDI    r4, -20
        ST      r2, [r4+0]
        ST      r2, [r4+4]
        ST      r2, [r4+8]
        ST      r2, [r4+12]
        ST      r2, [r4+16]
        ST      r2, [r4+24]
        LDPC    r1, low
        LDI     r3, 8
check:
        LD      r5, [r1+0]
        SUB     r0, r5, r2
        BNEZ    fail
        ADDI    r1, 4
        ADDI    r3, -1
        CMPI    r3, 0
        BNEZ    check
        LDPC    r2, pass
fail:
        LDI     r4, 0
        ADDI    r4, -4
        ST      r2, [r4+0]
        HALT
