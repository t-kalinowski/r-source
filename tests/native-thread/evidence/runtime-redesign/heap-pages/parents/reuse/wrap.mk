# Run in src/main of a complete Linux x86-64 shared build.
here := $(dir $(abspath $(firstword $(MAKEFILE_LIST))))
include Makefile

.PHONY: count
count:
	test -d "$(scratch)"
	$(CC) -O2 -fPIC -fvisibility=hidden -c $(here)wrap.c -o $(scratch)/wrap.o
	$(DYLIB_LINK) $(LIBR_LDFLAGS) -o $(scratch)/libR.so \
	  $(libR_la_OBJECTS) $(libR_la_LIBADD) $(scratch)/wrap.o \
	  -Wl,--wrap=R_live_init_evaluator -Wl,--wrap=R_live_new_stacks \
	  -Wl,--wrap=R_live_free_stacks -Wl,-T,$(here)../../../dispatch/startup/wrap.ld
	python3 -B $(here)verify.py $(top_builddir)/lib/libR.so $(scratch)/libR.so
