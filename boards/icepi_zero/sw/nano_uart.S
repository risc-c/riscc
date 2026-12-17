// 50 MHz, 115200 baud, 8N1. Shift the start bit, payload and stop bit
// together. The stop bit doubles as the loop sentinel. DDC remains released.
        .section .text.jalz.uart_tx,"ax",@progbits
        .globl uart_tx
        .type uart_tx,@function
uart_tx:
        LUI     r2, 128
        LDI     r3, 1
        ANDI    r1, 255
        LUI     r0, 1
        OR      r1, r1, r0
        ADD     r1, r1, r1
.Lbit:
        AND     r0, r1, r3
        ORI     r0, 6
        ST      r0, [r2+0]
        SRLI    r1, r1, 1
        // 4 * (19 + 19) + 2 * 35 delay clocks; 435 clocks per bit.
        LDI     r0, 4
.Ldelay:
        ADDI    r0, -1
        BNEZ    .Ldelay
        NOP
        NOP
        MOV     r0, r1
        BNEZ    .Lbit
        JMP     r7
        .size uart_tx, . - uart_tx
