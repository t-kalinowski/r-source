options(threads = 3L, warn = 2)

# Compare the permutation and all its attributes, including the ends
# of the groups and the size of the largest group.
utf8 <- enc2utf8("\u00e4")
bytes <- utf8
Encoding(bytes) <- "bytes"
keys <- list(integer(), NA_integer_, c(TRUE, FALSE, NA, TRUE, NA),
             c(0, -0, NA, NaN, -Inf, Inf, 1, 1 + 1e-13, 1 - 1e-13),
             c(0L, -2147483647L, 2147483647L, NA_integer_, 0L),
             c("z", "y", "a"), c("a", "a", "b", NA),
             c("z", "x", "z", NA, "a", NA, "x", ""),
             c("a", utf8, bytes), c(utf8, bytes, bytes, utf8),
             c(utf8, bytes, "a"),
             factor(c("c", NA, "a", "c", "b")))
expected <- lapply(keys, grouping)
stopifnot(identical(mtlapply(keys, grouping), expected))
permutation <- expected[[4L]]
stopifnot(identical(wait(background({ permutation })), permutation))

# Later keys split only ties in earlier keys. Within each tie, character
# groups can occur in a different order. The same strings also occur
# in the session's radix sort while these jobs are running.
words <- rep(c("z", "b", "a", "z", NA, "b", "", "a"), 750L)
ids <- rep(c(1L, 2L, 1L, 3L, NA_integer_), 1200L)
values <- rep(c(1, 1 + 1e-13, 2, 2 - 1e-13, NA, NaN), 1000L)
group <- function(x, y, z) {
    list(grouping(x, y, z), grouping(y, z, x), grouping(z, x, y),
         order(z, x, method = "radix"))
}
invisible(compiler::enableJIT(0L))
for (fn in list(group, compiler::cmpfun(group))) {
    jobs <- lapply(1:3, function(i) background(fn(words, ids, values)))
    expected <- fn(words, ids, values)
    invisible(gc())
    for (job in jobs) stopifnot(identical(wait(job), expected))
}
stopifnot(is.null(wait(background(grouping()))))
cat("Grouping preserves ties, numeric rounding and group boundaries\n")
