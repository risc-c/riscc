// Save at the head of the current thread descriptor, never below r7:
// an interrupted leaf may have scratch there or have repurposed r7 entirely.
#define SLOT(n) [r0 + n * __SIZEOF_POINTER__]
        .section .bss.riscc_irq_stack,"aw",@nobits
        .balign __SIZEOF_POINTER__
        // Only the masked scheduler runs here, not application handlers.
        .zero 16 * __SIZEOF_POINTER__
.Lscheduler_top:

        .section .text.riscc_os_switch,"ax",@progbits
        .p2align 1
        .global __riscc_os_switch
        .type __riscc_os_switch,@function
__riscc_os_switch:
        // A voluntary switch enters masked and resumes at its C return PC.
        MFS     r0, S3
        MTS     S0, r0
        .size __riscc_os_switch, . - __riscc_os_switch

        .global __riscc_irq_vector
        .type __riscc_irq_vector,@function
__riscc_irq_vector:
        MTS     S1, r0
#ifdef __RISCC_RC32__
        LDPC    r0, .Lcurrent
#else
        LDI16   r0, __riscc_os_current
#endif
        LD      r0, [r0+0]
        ST      r1, SLOT(1)
        ST      r2, SLOT(2)
        ST      r3, SLOT(3)
        ST      r4, SLOT(4)
        ST      r5, SLOT(5)
        ST      r6, SLOT(6)
        ST      r7, SLOT(7)
        .macro save_s reg, slot
        MFS     r1, \reg
        ST      r1, SLOT(\slot)
        .endm
        save_s  S1, 0
        save_s  S2, 8
        save_s  S3, 9
        save_s  S4, 10
        save_s  S5, 11
        save_s  S6, 12
        save_s  S7, 13
        save_s  S0, 14
#ifdef __RISCC_RC32__
        LDPC    r7, .Lstack
#else
        LDI16   r7, .Lscheduler_top
#endif
        JALL    S3, __riscc_os_schedule
        MOV     r0, r1
        .macro restore_s reg, slot
        LD      r1, SLOT(\slot)
        MTS     \reg, r1
        .endm
        restore_s S0, 14
        restore_s S7, 13
        restore_s S6, 12
        restore_s S5, 11
        restore_s S4, 10
        restore_s S3, 9
        restore_s S2, 8
        LD      r7, SLOT(7)
        LD      r6, SLOT(6)
        LD      r5, SLOT(5)
        LD      r4, SLOT(4)
        LD      r3, SLOT(3)
        LD      r2, SLOT(2)
        LD      r1, SLOT(1)
        LD      r0, SLOT(0)
        RETI    S0
        .size __riscc_irq_vector, . - __riscc_irq_vector
#ifdef __RISCC_RC32__
        .p2align 2
.Lcurrent:
        .long   __riscc_os_current
.Lstack:
        .long   .Lscheduler_top
#endif
