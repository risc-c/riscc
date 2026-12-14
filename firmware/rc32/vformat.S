/* Compact RC32 Full formatter. Keep conversions in sync with libc/printf.c.
 * r1 = put(context, byte), r2 = context, r3 = format, [sp] = va_list.
 * All supported arguments (including long and pointers) occupy one native
 * slot. Advance the by-value cursor in its incoming slot, not the caller's
 * va_list. The low byte of a promoted int is at the lowest address.
 *
 * The first 12 bytes of the frame hold digits built backwards and a sign,
 * or the one/two bytes of a character or unrecognized conversion. Only
 * r4-r6 and the stack survive a sink call. S5 and S6 are never touched.
 */
#define BUFFER_END  12
#define PUT         12
#define CONTEXT     16
#define SAVE_R4     20
#define SAVE_R5     24
#define SAVE_R6     28
#define LINK        32
#define WRITTEN     36
#define FORMAT      40
#define PAD         44
#define LEFT        48
#define WIDTH       52
#define FRAME       56
#define ARGS        FRAME

        .section .text.__riscc_vformat,"ax",@progbits
        .p2align 2
        .global __riscc_vformat
        .hidden __riscc_vformat
        .type   __riscc_vformat,@function
__riscc_vformat:
        ADDI    r7, -FRAME
        ST      r1, [r7 + PUT]
        ST      r2, [r7 + CONTEXT]
        ST      r4, [r7 + SAVE_R4]
        ST      r5, [r7 + SAVE_R5]
        ST      r6, [r7 + SAVE_R6]
        MFS     r0, S3
        ST      r0, [r7 + LINK]
        MOV     r5, r3
        LDI     r4, 0
        JMP8    .Lscan

.Ldone:
        MOV     r1, r4
        LD      r4, [r7 + SAVE_R4]
        LD      r5, [r7 + SAVE_R5]
        LD      r6, [r7 + SAVE_R6]
        LD      r0, [r7 + LINK]
        ADDI    r7, FRAME
        JALR    S0, r0

/* Keep the count and format cursor live across runs of literal bytes. */
.Lliteral:
        LD      r1, [r7 + CONTEXT]
        LD      r0, [r7 + PUT]
        ADDI    r4, 1
        JALR    S3, r0
.Lscan:
        LDB     r2, [r5]
        ADDI    r5, 1
        MOV     r0, r2
        BEQZ    .Ldone
        CMPI    r2, 37                  /* '%' */
        BNEZ    .Lliteral

/* r3 = width, r4 = left justify, r6 = pad byte. Accept repeated flags. */
.Lflags:
        ST      r4, [r7 + WRITTEN]
        LDI     r3, 0
        LDI     r4, 0
        LDI     r6, 32
.Lflag:
        LDB     r1, [r5]
        ADDI    r5, 1
        CMPI    r1, 45                  /* '-' */
        BEQZ    .Lleft
        CMPI    r1, 48                  /* '0' */
        BNEZ    .Lwidth
        LDI     r6, 48
        JMP8    .Lflag
.Lleft:
        LDI     r4, 1
        JMP8    .Lflag
.Lwidth:
        ST      r4, [r7 + LEFT]
        LDI     r2, 10
.Ldigit:
        CMPI    r1, 48
        SLTU    r0, r0, r2
        BEQZ    .Lmodifier
        MUL     r3, r3, r2
        ADD     r3, r3, r1
        ADDI    r3, -48
        LDB     r1, [r5]
        ADDI    r5, 1
        JMP8    .Ldigit
.Lmodifier:
        CMPI    r1, 108                 /* 'l': same slot and width as int */
        BNEZ    .Lconversion
        LDB     r1, [r5]
        ADDI    r5, 1
.Lconversion:
        ST      r5, [r7 + FORMAT]
        MOV     r4, r7
        LD      r2, [r7 + ARGS]
        CMPI    r1, 37                  /* '%' */
        BEQZ    .Lcharacter
        /* Tentatively advance one slot. Only recognized conversions load
         * through r2; restore the cursor on the unknown path below. */
        CMPI    r2, -4
        ST      r0, [r7 + ARGS]
        CMPI    r1, 99                  /* 'c' */
        BEQZ    .Lgetchar
        CMPI    r1, 115                 /* 's' */
        BEQZ    .Lstring
        CMPI    r1, 100                 /* 'd' */
        BEQZ    .Lsigned
        CMPI    r1, 105                 /* 'i' */
        BEQZ    .Lsigned
        CMPI    r1, 117                 /* 'u' */
        BEQZ    .Lunsigned
        CMPI    r1, 112                 /* 'p' */
        BEQZ    .Lpointer
        CMPI    r1, 88                  /* 'X' */
        BEQZ    .Lupper
        CMPI    r1, 120                 /* 'x' */
        BEQZ    .Llower

/* Ignore width and consume no argument. For a trailing conversion, emit
 * just '%' and resume at the NUL, never at the byte beyond it. */
        ST      r2, [r7 + ARGS]
        LDI     r3, 0
        LDI     r2, 37
        MOV     r0, r1
        BNEZ    .Lunknown
        ADDI    r5, -1
        ST      r5, [r7 + FORMAT]
        MOV     r1, r2
        JMP8    .Lcharacter
.Lunknown:
        STB     r2, [r4]
        CMPI    r4, -1                  /* r0 = buffer + 1 */
        STB     r1, [r0]
        LDI     r5, 2
        JMP8    .Lspace
.Lgetchar:
        LDB     r1, [r2]
.Lcharacter:
        STB     r1, [r4]
        LDI     r5, 1
        JMP8    .Lspace
.Lstring:
        LD      r4, [r2 + 0]
        MOV     r0, r4
        BNEZ    .Lstrlen
        LDPC    r4, .Lnull_ptr
.Lstrlen:
        MOV     r5, r4
.Llen:
        LDB     r0, [r5]
        ADDI    r5, 1
        BNEZ    .Llen
        ADDI    r5, -1
        SUB     r5, r5, r4
        OR      r0, r5, r3              /* empty string with no padding */
        BEQZ    .Lresume
.Lspace:
        LDI     r6, 32
        JMP8    .Lemit

        .p2align 2
.Lnull_ptr:
        .long   .Lnull
#ifdef __RISCC_MULHU__
.Lreciprocal:
        .long   0xcccccccd
#endif
.Lpointer:
        MOV     r0, r3
        BNEZ    .Llower
        LDI     r3, 4
        LDI     r6, 48
.Llower:
        LDI     r5, 87                  /* 'a' - 10 */
        JMP8    .Lload

/* Mid-function so the scanner and both output loops are in JMP8 range. */
.Lresume:
        LD      r4, [r7 + WRITTEN]
        LD      r5, [r7 + FORMAT]
        JMP8    .Lscan

.Lupper:
        LDI     r5, 55                  /* 'A' - 10 */
.Lload:
        LD      r1, [r2 + 0]
        JMP8    .Ldigits
.Lunsigned:
        LDI     r5, 0
        JMP8    .Lload
.Lsigned:
        LD      r1, [r2 + 0]
        LDI     r5, 0
        MOV     r0, r1
        BGEZ    .Ldigits
        SUB     r1, r5, r1              /* modulo 2^32, including INT_MIN */
        ADDI    r5, -1

/* r5 selects decimal (0 or -1 for a minus sign) or hex (positive
 * letter offset). Build both representations backwards in the buffer. */
.Ldigits:
        ST      r3, [r7 + WIDTH]
        ADDI    r4, BUFFER_END
.Lnext_digit:
        CMPI    r5, 1
        BLTZ    .Ldecimal
        MOV     r2, r1
        ANDI    r2, 15
        SRLI    r1, r1, 4
        CMPI    r2, 10
        BLTZ    .Lsmall
        ADD     r2, r2, r5
        JMP8    .Lstore
.Ldecimal:
#ifdef __RISCC_MULHU__
        /* Exact q = (n * ceil(2^35 / 10)) >> 35. MULHU overwrites
         * r3 with the high half; retain n in r1 for the remainder. */
        LDPC    r3, .Lreciprocal
        MULHU   r2, r3, r1
        SRLI    r3, r3, 3
#else
        /* Shift/add reciprocal as in printf.c: at most one below n/10. */
        SRLI    r0, r1, 1
        SRLI    r2, r1, 2
        ADD     r0, r0, r2
        SRLI    r2, r0, 4
        ADD     r0, r0, r2
        SRLI    r2, r0, 8
        ADD     r0, r0, r2
        SRLI    r2, r0, 8
        SRLI    r2, r2, 8
        ADD     r0, r0, r2
        SRLI    r3, r0, 3
#endif
        LDI     r0, 10
        MUL     r2, r3, r0
        SUB     r2, r1, r2
#ifndef __RISCC_MULHU__
        CMPI    r2, 10
        BLTZ    .Lcorrect
        ADDI    r2, -10
        ADDI    r3, 1
.Lcorrect:
#endif
        MOV     r1, r3
.Lsmall:
        ADDI    r2, 48
.Lstore:
        ADDI    r4, -1
        STB     r2, [r4]
        MOV     r0, r1
        BNEZ    .Lnext_digit
        LD      r3, [r7 + WIDTH]
        MOV     r0, r5
        BGEZ    .Lnumber
        CMPI    r6, 48
        BNEZ    .Lsign
        LD      r0, [r7 + LEFT]
        BNEZ    .Lsign

/* Leading zeros go after the sign. Count it even if the sink truncates,
 * and reduce a nonzero field width by one; otherwise buffer the sign. */
        LD      r1, [r7 + CONTEXT]
        LD      r0, [r7 + PUT]
        LDI     r2, 45
        JALR    S3, r0
        LD      r0, [r7 + WRITTEN]
        ADDI    r0, 1
        ST      r0, [r7 + WRITTEN]
        LD      r3, [r7 + WIDTH]
        MOV     r0, r3
        BEQZ    .Lnumber
        ADDI    r3, -1
        JMP8    .Lnumber
.Lsign:
        ADDI    r4, -1
        LDI     r2, 45
        STB     r2, [r4]
.Lnumber:
        CMPI    r7, -BUFFER_END
        SUB     r5, r0, r4

/* r4 = text, r5 = length, r6 = pad byte. Account for max(width, length)
 * once, then use r6 as the remaining padding count. Each loop drains its
 * count before testing the other, including empty strings in either order. */
.Lemit:
        LD      r1, [r7 + WRITTEN]
        SLTU    r0, r5, r3
        BNEZ    .Lwide
        MOV     r3, r5
.Lwide:
        ADD     r1, r1, r3
        ST      r1, [r7 + WRITTEN]
        LD      r0, [r7 + LEFT]
        BEQZ    .Lright
        LDI     r6, 32
        MOV     r0, r5                  /* text first only if left and nonempty */
.Lright:
        ST      r6, [r7 + PAD]
        SUB     r6, r3, r5
        BNEZ    .Ltext
        MOV     r0, r6
        BEQZ    .Lcheck_text
.Lpadding:
        LD      r2, [r7 + PAD]
        LD      r1, [r7 + CONTEXT]
        LD      r0, [r7 + PUT]
        JALR    S3, r0
        ADDI    r6, -1
        MOV     r0, r6
        BNEZ    .Lpadding
.Lcheck_text:
        MOV     r0, r5
        BEQZ    .Lresume
.Ltext:
        LDB     r2, [r4]
        LD      r1, [r7 + CONTEXT]
        LD      r0, [r7 + PUT]
        ADDI    r4, 1
        JALR    S3, r0
        ADDI    r5, -1
        MOV     r0, r5
        BNEZ    .Ltext
        MOV     r0, r6
        BEQZ    .Lresume
        JMP8    .Lpadding
        .size   __riscc_vformat, .-__riscc_vformat

        .section .rodata.__riscc_vformat,"a",@progbits
.Lnull:
        .asciz  "(null)"
