; Boot from the EBR, write and execute the last local word, then fall
; through into the external memory at 0x0780. The testbench supplies a RET.
.text
.globl start
start:
    LDI16 r1, 0x077e
    LDI16 r2, 0x0780
    LD    r3, [r1+0]
    ST    r3, [r2+0]
    LDI   r4, 0x5a
    STB   r4, [r1]
    LDB   r5, [r1]
    STB   r5, [r2]
    ADDI  r1, 1
    ADDI  r2, 1
    LDI   r4, 0x98       ; high byte of LDI r3, 0x5a
    STB   r4, [r1]
    LDB   r5, [r1]
    STB   r5, [r2]
    LDB   r6, [r2]
    ADDI  r2, -1
    LDB   r5, [r2]
    LD    r4, [r2+0]
    ADDI  r1, -1
    JALR  r7, r1
    LDI16 r1, 0xfffe
    ST    r3, [r1+0]
    ST    r4, [r1+0]
    ST    r5, [r1+0]
    ST    r6, [r1+0]
    ST    r2, [r1+0]
    .org 0x077e
    .short 0xa53c
