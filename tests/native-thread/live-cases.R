options(threads = 3L, threads.direct = TRUE, warn = 2)

v <- rep(c(0, 1, NA, NaN, Inf, 2), 40L)
m <- matrix(v, ncol = 2L)
df <- data.frame(x = v, y = factor(letters[1:3]), row.names = paste0("r", seq_along(v)))
cols <- list(a = v, b = v > 1, c = seq_along(v), s = rep(c("a", NA), 120L),
             z = v + 1i, m = cbind(v, rev(v)))
inputs <- list(v, m, df, df[, FALSE], cols, v[0], m[0, ], 1:512)
for (f in list(complete.cases, compiler::cmpfun(function(x) stats::complete.cases(x)))) {
    stopifnot(identical(mtlapply(inputs, f), lapply(inputs, complete.cases)))
}
job <- background(stats::complete.cases(cols, df, v, seq_along(v)))
stopifnot(identical(wait(job), complete.cases(cols, df, v, seq_along(v))),
          thread_info(job)[["native_calls"]] == 1L)
bad <- tryCatch(wait(background(stats::complete.cases(v, m))), error = identity)
stopifnot(inherits(bad, "thread_error"),
          grepl("same length", conditionMessage(bad), fixed = TRUE))
# The number of cases of a zero-column data frame comes from the
# length of row.names, also when it follows a previous argument.
for (empty in list(df[, FALSE], data.frame(row.names = seq_along(v)), data.frame())) {
    first <- seq_len(nrow(empty))
    expected <- rep(TRUE, length(first))
    stopifnot(identical(wait(background(complete.cases(first, empty))), expected),
              identical(complete.cases(first, empty), expected))
}
stopifnot(identical(wait(background({
    gctorture(TRUE)
    stats::complete.cases(cols, df, v)
})), complete.cases(cols, df, v)), thread_info()$snapshot_workers == 0L)
cat("Direct complete cases, mixed columns, dimensions and variadic errors passed\n")
