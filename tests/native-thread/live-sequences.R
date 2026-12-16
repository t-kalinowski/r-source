options(threads = 3L, threads.direct = TRUE, warn = 2)
library(threadpolicy)

sequences <- function(x, times) {
    list(seq.int(from = 6, to = 1, by = -0.5),
         seq.int(1L, 3L, length.out = 6L), seq.int(along.with = x),
         seq(-0.5, 2, length.out = 4L),
         sequence(times, from = 2:4, by = 3:1),
         rep(x, each = 2, length.out = 10L),
         rep(x, times), rep.int(x, times), rep_len(x, 10L))
}
e <- new.env()
for (x in list(3:1, as.double(1:3), c(1i, 2i, 3i), c(TRUE, FALSE, NA),
               raw(3), c("a", "b", "c"), list(e, e, 1L),
               setNames(1:3, letters[1:3]), factor(c("b", "a", NA)))) {
    # A compiled literal can be reused after the session's own sequence()
    # materialized it in the previous iteration.
    times <- seq_len(length(x))
    stopifnot(!native_materialized(times))
    jobs <- list(background(sequences, x, times),
                 background(compiler::cmpfun(sequences), x, times))
    actual <- lapply(jobs, wait)
    stopifnot(!native_materialized(times))
    expected <- sequences(x, times)
    for (value in actual) stopifnot(identical(value, expected))
}

resize <- function(x) {
    length(x) <- 5L
    grown <- x
    length(x) <- 2L
    list(grown, x)
}
inputs <- list(3:1, as.double(1:3), c(1i, 2i, 3i), c(TRUE, FALSE, NA),
               as.raw(1:3), c("a", "b", "c"), list(e, e, 1L),
               setNames(as.double(1:3), letters[1:3]), expression(f(), g(), h()))
stopifnot(identical(mtlapply(inputs, resize), lapply(inputs, resize)))
stress <- function(x) {
    gctorture(TRUE)
    length(x) <- 2L
    x
}
long <- as.double(seq_len(1000000L))
job <- background(stress, long)
stopifnot(identical(wait(job), c(1, 2)), !native_materialized(long),
          thread_info(job)[["peak_heap_bytes"]] < 8 * length(long))
named <- setNames(as.double(1:3), letters[1:3])
stopifnot(identical(wait(background(stress, named)), named[1:2]))

# Each factor product needs its own buffer for the new labels.
cross <- function(a, b) {
    for (i in 1:10) z <- a:b
    z
}
inputs <- lapply(1:3, function(i) factor(paste0(i, c("one", "two", "three"))))
jobs <- lapply(inputs, function(x) background(cross, x, x))
invisible(gc())
for (i in 1:3) stopifnot(identical(wait(jobs[[i]]), cross(inputs[[i]], inputs[[i]])))
bad <- wait(background(tryCatch(rep(1:3, -1L), error = conditionMessage)))
stopifnot(identical(bad, tryCatch(rep(1:3, -1L), error = conditionMessage)),
          thread_info()$snapshot_workers == 0L)
for (setting in c("true", "false")) {
    Sys.setenv("_R_CHECK_LENGTH_COLON_" = setting)
    range <- function(x) tryCatch(suppressWarnings(x:4), error = conditionMessage)
    stopifnot(identical(wait(background(range, 1:2)), range(1:2)))
}
cat("Direct sequences, replication and crossed factors passed\n")
