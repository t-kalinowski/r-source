# Run from src/main of an existing shared-library build.
include Makefile

ifneq ($(realpath $(srcdir)),$(source))
$(error Use a completed --enable-R-shlib build from $(source))
endif

objects = $(patsubst %.c,%.o,$(wildcard $(scratch)/*.c))
# Keep replacements in their usual positions. The dispatch trace adds
# a reporter immediately before apply.o.
trace_objects = $(foreach o,$(libR_la_OBJECTS),\
  $(if $(filter apply.o,$(o)),$(filter $(scratch)/trace.o,$(objects))) \
  $(if $(filter $(scratch)/$(o),$(objects)),$(scratch)/$(o),$(o)))

$(scratch)/%.o: $(scratch)/%.c
	$(CC) $(ALL_CPPFLAGS) $(ALL_CFLAGS) $(trace_flags) -I$(srcdir) -c $< -o $@

.PHONY: trace
trace: $(objects)
	$(DYLIB_LINK) $(LIBR_LDFLAGS) -o $(scratch)/libR.so $(trace_objects) $(libR_la_LIBADD)
