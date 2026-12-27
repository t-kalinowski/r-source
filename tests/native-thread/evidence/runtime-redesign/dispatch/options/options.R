# Append this many inert options before the benchmark sets its width.
local({
    dll <- normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE)
    stopifnot(any(endsWith(readLines("/proc/self/maps"), dll)))
    extra <- as.integer(Sys.getenv("EXTRA_OPTIONS"))
    size <- length(.Options)
    stopifnot(extra >= 0L, is.null(getOption("threads")),
              is.null(getOption("threads.rng")), is.null(getOption("threads.native")))
    if (extra) {
        labels <- sprintf("inert.option.%04d", seq_len(extra))
        options(setNames(as.list(seq_len(extra)), labels))
    }
    stopifnot(length(.Options) == size + extra)
    message("Options before setting threads: ", length(.Options))
})
