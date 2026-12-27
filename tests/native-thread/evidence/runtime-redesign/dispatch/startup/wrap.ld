/* Give the timer its own executable page after the usual sections. */
SECTIONS {
  .init_timer ALIGN(CONSTANT(MAXPAGESIZE)) : { */wrap.o(.text* .rodata*) }
}
INSERT AFTER .bss;
