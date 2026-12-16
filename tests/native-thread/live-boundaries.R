options(threads = 2L, warn = 2)
library(threadpolicy)
# Reading a deferred string can populate its cache. A worker cannot install
# a pointer to its private storage in a session-owned ALTREP object.
first <- function(x) x[[1L]]
text <- as.character(seq_len(10000L))
message <- tryCatch(wait(background(first, text)), thread_error = conditionMessage)
stopifnot(grepl("ALTREP", message, fixed = TRUE))

# Integer and double ranges have immutable descriptors. Reading them does
# not populate the session's expansion cache. Writes use a private copy.
inspect_range <- function(x)
    list(length(x), x[[1L]], x[[length(x)]], x[2:4], sum(x), min(x), max(x))
replace_first <- function(x) {
    x[[1L]] <- 5L
    x
}
arithmetic <- function(x) x + x
for (x in list(1:100000, 100000:1, as.double(1:100000), as.double(100000:1))) {
    stopifnot(!native_materialized(x))
    readers <- list(background(inspect_range, x),
                    background(compiler::cmpfun(inspect_range), x))
    answers <- lapply(readers, wait)
    changed <- wait(background(replace_first, x))
    twice <- wait(background(arithmetic, x))
    stopifnot(!native_materialized(x), identical(answers[[1L]], answers[[2L]]),
              identical(answers[[1L]], inspect_range(x)),
              identical(changed, replace_first(x)), x[[1L]] != 5L,
              identical(twice, x + x))
}

# Ranges created on a worker retain their compact representation through
# transfer. The session takes over dispatch after the future is gone.
generate <- function(start, end) start:end
for (start in c(100000L, 3e9)) {
    job <- background(generate, start, start - 99999)
    range <- wait(job)
    stopifnot(thread_info(job)[["adopted_bytes"]] < 100000)
    rm(job)
    invisible(gc())
    stopifnot(!native_materialized(range), identical(range, start:(start - 99999)))
}

danger <- function() .Call("unsupported")
message <- tryCatch(wait(background(danger)), thread_error = conditionMessage)
stopifnot(grepl(".Call", message, fixed = TRUE))
stopifnot(identical(wait(background(first, list(12L))), 12L))
cat("Shared ALTREP and native boundaries passed\n")
