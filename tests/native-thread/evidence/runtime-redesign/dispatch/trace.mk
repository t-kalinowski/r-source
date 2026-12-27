# Run from src/main of an existing shared-library build.
include Makefile

ifneq ($(realpath $(srcdir)),$(source))
$(error Use a completed --enable-R-shlib build from $(source))
endif

objects = $(patsubst %.c,%.o,$(wildcard $(scratch)/*.c))
$(scratch)/%.o: $(scratch)/%.c
	$(CC) $(ALL_CPPFLAGS) $(ALL_CFLAGS) $(trace_flags) -I$(srcdir) -c $< -o $@

.PHONY: trace
trace: $(objects)
	$(DYLIB_LINK) $(LIBR_LDFLAGS) -o $(scratch)/libR.so $(objects) \
	  $(filter-out $(notdir $(objects)),$(libR_la_OBJECTS)) $(libR_la_LIBADD)
