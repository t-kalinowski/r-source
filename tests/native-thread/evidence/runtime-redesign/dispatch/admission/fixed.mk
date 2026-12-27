# Run via fixed.py in src/main of the control build.
include Makefile

ifneq ($(realpath $(srcdir)),$(source))
$(error Use a completed --enable-R-shlib build from $(source))
endif

variants := base split entry
.PHONY: fixed
fixed: $(addprefix $(scratch)/,$(addsuffix /libR.so,$(variants)))

$(scratch)/threads.o: $(scratch)/threads.c
	$(CC) $(ALL_CPPFLAGS) $(ALL_CFLAGS) -I$(srcdir) -c $< -o $@

$(scratch)/%/libR.so: $(scratch)/threads.o
	$(DYLIB_LINK) $(LIBR_LDFLAGS) -o $@ \
	  $(patsubst threads.o,$<,$(libR_la_OBJECTS)) $(libR_la_LIBADD) \
	  -Wl,-T,$(@D)/order.ld
