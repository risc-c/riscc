/* Flat 64 KiB image used for the foreign Embench size/correctness matrix. */
ENTRY(_start)
MEMORY { RAM (rwx) : ORIGIN = 0, LENGTH = 0x10000 }

SECTIONS
{
    .vectors : { KEEP(*(.vectors)) } > RAM
    .text : ALIGN(4) {
        KEEP(*(.text._start))
        *(.text .text.*)
    } > RAM
    .rodata : ALIGN(4) { *(.rodata .rodata.* .srodata .srodata.*) } > RAM
    .data : ALIGN(4) { *(.data .data.* .sdata .sdata.*) } > RAM
    .bss (NOLOAD) : ALIGN(4) {
        __bss_start = .;
        *(.bss .bss.* .sbss .sbss.* COMMON)
        . = ALIGN(4);
        __bss_end = .;
    } > RAM

    __image_end = .;
    __stack_top = 0xfff0;
    ASSERT(__image_end <= __stack_top - 4096,
           "Embench image leaves less than 4 KiB for the stack")

    /DISCARD/ : {
        *(.comment .note.GNU-stack .eh_frame)
        *(.ARM.exidx* .ARM.extab*)
    }
}
