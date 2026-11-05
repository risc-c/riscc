; Self-checking ADDS test.  The instruction reads S[a] and R[b], then
; writes R[ddd].  Keep the result store in the common low-memory test map.
.text
start:
        LDI16   r1, 0x1234
        MTS     S3, r1
        LDI16   r0, 0x4321
        ADDS    r2, S3, r0
        LDI16   r3, 0x5555
        SUB     r0, r2, r3
        BNEZ    fail

        ; Source values are captured before rd is written, including rd == rb.
        LDI16   r0, 0x4321
        ADDS    r0, S3, r0
        LDI16   r3, 0x5555
        SUB     r0, r0, r3
        BNEZ    fail

        LDI16   r7, 0x600d
        JMP8    finish
fail:
        LDI16   r7, 0x0bad
finish:
        LDI16   r6, 0xfffe
        ST      r7, [r6 + 0]
        HALT
