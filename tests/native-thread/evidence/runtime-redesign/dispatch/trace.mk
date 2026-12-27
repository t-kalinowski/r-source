# Run from src/main of an existing shared-library build.
include Makefile

ifneq ($(realpath $(srcdir)),$(source))
$(error Use a completed --enable-R-shlib build from $(source))
endif

objects = $(addprefix $(scratch)/,apply.o live.o threads.o trace.o)
$(scratch)/%.o: $(scratch)/%.c
	$(CC) $(ALL_CPPFLAGS) $(ALL_CFLAGS) -I$(srcdir) -c $< -o $@

.PHONY: trace
trace: $(objects)
	$(DYLIB_LINK) $(LIBR_LDFLAGS) -o $(scratch)/libR.so $(objects) \
	  $(filter-out threads.o live.o apply.o,$(libR_la_OBJECTS)) $(libR_la_LIBADD)
