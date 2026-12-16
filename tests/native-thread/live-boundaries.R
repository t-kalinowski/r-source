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
for (x in list(1:100000, 100000:1, as.double(1:100000), as.double(100000:1))) {
    stopifnot(!native_materialized(x))
    readers <- list(background(inspect_range, x),
                    background(compiler::cmpfun(inspect_range), x))
    answers <- lapply(readers, wait)
    changed <- wait(background(replace_first, x))
    stopifnot(!native_materialized(x), identical(answers[[1L]], answers[[2L]]),
              identical(answers[[1L]], inspect_range(x)),
              identical(changed, replace_first(x)), x[[1L]] != 5L)
}

danger <- function() .Call("unsupported")
message <- tryCatch(wait(background(danger)), thread_error = conditionMessage)
stopifnot(grepl(".Call", message, fixed = TRUE))
stopifnot(identical(wait(background(first, list(12L))), 12L))
cat("Shared ALTREP and native boundaries passed\n")
