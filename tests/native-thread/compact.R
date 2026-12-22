# Shared compact sequences remain unexpanded during indexed reads.
library(threadpolicy)
options(threads = 2L, warn = 2)

# Both c() and unlist() obtain typed pointers to read their inputs.
# Accessing an existing sequence must leave its session storage compact.
combine <- function(x) list(c(x, 5L), c(-1, x), unlist(list(x, 0L)),
                            c(seq_len(20L), 10L), c(1L, as.double(20:1)))
for (x in list(1:5000, as.double(5000:1))) {
    job <- background(combine, x)
    result <- wait(job)
    stopifnot(!native_materialized(x), thread_info(job)[["exclusive"]] == 0,
              identical(result, combine(x)))
}
for (x in list(1:2000000, 2000000:1, as.double(1:2000000),
               as.double(2000000:1), 3000000000:3002000000)) {
    f <- background(list(x, sum(x), x[[length(x)]]))
    y <- wait(f)
    stopifnot(identical(y, list(x, sum(x), x[[length(x)]])),
              !native_materialized(x))
    old <- x[[1L]]
    y[[1L]][[1L]] <- -1L
    stopifnot(identical(x[[1L]], old), identical(wait(f)[[1L]], x))
}

# Return worker-created sequences, including a double sequence whose
# endpoints fit in an integer. Attributes must survive the round trip.
f <- background(as.double(2000000:1))
stopifnot(identical(wait(f), as.double(2000000:1)))
x <- 1:2000000
attr(x, "tag") <- "sequence"
stopifnot(identical(wait(background(x)), x))
cat("Compact integer and double sequence transfers passed\n")
