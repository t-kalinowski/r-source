# Run from src/main of a completed Linux --enable-R-shlib build.
here := $(dir $(abspath $(firstword $(MAKEFILE_LIST))))
include Makefile

.PHONY: wrap
wrap:
	test -d "$(scratch)"
	$(CC) $(ALL_CFLAGS) -fPIC -c $(here)wrap.c -o $(scratch)/wrap.o
	$(DYLIB_LINK) $(LIBR_LDFLAGS) -o $(scratch)/libR.so \
	  $(libR_la_OBJECTS) $(libR_la_LIBADD) \
	  $(scratch)/wrap.o -Wl,--wrap=R_live_init_evaluator -Wl,-T,$(here)wrap.ld
	objdump -dw --disassemble=R_live_init_evaluator $(top_builddir)/lib/libR.so \
	  | sed -n '/<R_live_init_evaluator>:/,/^$$/p' > $(scratch)/original.asm
	objdump -dw --disassemble=R_live_init_evaluator $(scratch)/libR.so \
	  | sed -n '/<R_live_init_evaluator>:/,/^$$/p' > $(scratch)/wrapped.asm
	test -s $(scratch)/original.asm
	cmp $(scratch)/original.asm $(scratch)/wrapped.asm
