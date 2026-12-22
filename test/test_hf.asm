; RC32 Full extension checks, using the same result port as test_rc32_isa_irq.
.text
.global start
start:
        ; test_rc32_mullhu: rb aliases the low destination; consume both results.
        LDPC    r1, left
        LDPC    r3, right
        MULLHU  r3, r1, r3
        LDPC    r4, product_low
        SUB     r0, r3, r4
        BNEZ    fail
        LDPC    r4, product_high
        SUB     r0, r1, r4
        BNEZ    fail

        ; Forward the S-bank write, alias rd with rb, and wrap through zero.
        LDPC    r2, all_ones
        LDI     r0, 1
        MTS     S3, r2
        ADDS    r0, S3, r0
        BNEZ    fail
        ADDS    r5, S3, r3
        ADDI    r5, 1
        SUB     r0, r5, r3
        BNEZ    fail

        ; Compact VSH counts are masked to five bits.
        LDI     r1, 1
        LDI     r2, 63
        SLL     r1, r2
        LDPC    r4, sign_bit
        SUB     r0, r1, r4
        BNEZ    fail
        SRL     r1, r2
        CMPI    r1, 1
        BNEZ    fail
        LDI     r2, 32
        SRA     r4, r2
        LDPC    r3, sign_bit
        SUB     r0, r4, r3
        BNEZ    fail
        ADDI    r2, -1
        SRA     r4, r2
        CMPI    r4, -1
        BNEZ    fail
        LDI     r2, 17
        SRA     r3, r2
        LDPC    r4, shifted_sign
        SUB     r0, r3, r4
        BNEZ    fail

        ; Patch the immediate successor. The instruction port still sees the
        ; old LDI until the external invalidation completes.
        LDPC    r1, patch
        LDPC    r2, patch_address
        STH     r1, [r2]
        IFLUSH
successor:
        LDI     r5, 0
        CMPI    r5, 0x5a
        BNEZ    fail
        LDPC    r7, pass_value
        JMP8    finish
fail:
        LDPC    r7, fail_value
finish:
        LDPC    r6, result_address
        ST      r7, [r6+0]
        HALT

        .p2align 2
patch:          LDI r5, 0x5a
                HALT
patch_address:  .long successor
left:           .long 0x12345678
right:          .long 0x87654321
product_low:    .long 0x70b88d78
product_high:   .long 0x09a0cd05
all_ones:       .long 0xffffffff
sign_bit:       .long 0x80000000
shifted_sign:   .long 0xffffc000
pass_value:     .long 0x600d
fail_value:     .long 0x0bad
result_address: .long 0xfffffffc
