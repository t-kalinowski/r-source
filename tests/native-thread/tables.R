options(threads = 3L, warn = 2)
df <- data.frame(group = factor(rep(c("one", "two", "three"), 60L)),
                 x = rep(c(NA, seq(-2, 2, .25)), 10L))
breaks <- seq(-2, 2, .125)
summarize <- function(df) {
    bin <- cut(df$x, breaks, include.lowest = TRUE)
    counts <- table(df$group, bin, useNA = "ifany")
    list(summary(df), summary(df$x), bin, counts,
         prop.table(counts, 1L), as.data.frame(counts),
         stats::xtabs(~ group, df, na.action = stats::na.pass))
}
expected <- summarize(df)
stopifnot(identical(wait(background(summary(df))), expected[[1L]]),
          identical(wait(background(summarize(df))), expected),
          identical(mtlapply(rep(list(df), 8L), compiler::cmpfun(summarize)),
                    rep(list(expected), 8L)))

# The table's class and dimensions survive a second capture. Dispatch
# sees a table on both sides of the worker boundary.
counts <- expected[[4L]]
job <- background(counts)
stopifnot(identical(wait(then(job, as.data.frame)), as.data.frame(counts)))

values <- df$x
codes <- as.integer(expected[[3L]])
compute <- function() {
    list(cut(values, breaks, labels = FALSE, include.lowest = TRUE),
         tabulate(codes, nbins = length(breaks)))
}
job <- background(compute())
stopifnot(identical(wait(job), compute()), thread_info(job)[["worker_copy_bytes"]] == 0)

# table() should turn factor conversion warnings into errors without
# changing the session's warning policy, even inside an S3 method.
options(warn = 0L)
as.character.table_probe <- function(x, ...) {
    if (getOption("warn") != 0L) stop("table() changed warn")
    warning("bad labels")
    as.character(unclass(x))
}
probe <- structure(1:3, class = "table_probe")
convert <- function(x) tryCatch(table(x), error = conditionMessage)
handled <- function(x) {
    list(tryCatch(table(x), warning = conditionMessage),
         suppressWarnings(table(x)))
}
stopifnot(identical(convert(probe), "(converted from warning) bad labels"),
          identical(wait(background(convert, probe)), convert(probe)),
          identical(handled(probe), list("bad labels", table(x = 1:3))),
          identical(wait(background(handled, probe)), handled(probe)),
          identical(getOption("warn"), 0L))
cat("Summaries, cut, tabulation, proportions and table dispatch passed\n")
