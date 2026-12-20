# Shared compact sequences remain unexpanded during indexed reads.
library(threadpolicy)
options(threads = 2L, warn = 2)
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
