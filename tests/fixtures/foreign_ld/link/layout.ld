/* ENTRY(fake)
   fake = 1; */
ENTRY(boot_init)
MEMORY {
    ROM (rx) : ORIGIN = 0x1000, LENGTH = 64K
}
PHDRS {
    code PT_LOAD FLAGS(5);
}
SECTIONS {
    . = ORIGIN(ROM);
    .text ALIGN(16) :
    {
        __start = .;
        KEEP(*(.text .text.*))
        PROVIDE_HIDDEN(__end = .);
    } >ROM :code
    total = __end - __start;
    end_address = ADDR(.text) + total;
    /DISCARD/ : { *(.note*) }
}
ASSERT(total < LENGTH(ROM), "ENTRY(hidden) bogus = 2;")
