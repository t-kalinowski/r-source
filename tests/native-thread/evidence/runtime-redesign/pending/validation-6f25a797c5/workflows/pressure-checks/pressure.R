options(threads = 1L, warn = 2L)
args <- commandArgs(TRUE)
mode <- args[[1L]]
young <- as.integer(args[[2L]])
stopifnot(mode %in% c("write", "condition", "promote", "promoted-value"),
          young %in% c(0L, 24L))
stopifnot(identical(wait(background(42L)), 42L))
target <- new.env(parent = emptyenv())
target$x <- NULL
cell <- 1048576 / 8
limit <- ceiling(gc()["Vcells", "gc trigger"] / cell)
stopifnot(mem.maxVSize(limit) == limit)
cells <- as.integer((limit + 8) * cell)
if (young) {
    dead <- numeric(young * cell)
    rm(dead)
}
# Parsing switches the worker to exclusive execution. Exercise the
# same allocation on either side of that switch.
job <- switch(mode,
    write = background({target$x <- numeric(cells); 42L}),
    condition = background(stop(errorCondition("big", payload = numeric(cells)))),
    promote = background({x <- numeric(cells); invisible(parse(text = "1")); x}),
    `promoted-value` = background({invisible(parse(text = "1")); numeric(cells)}))
first <- tryCatch(wait(job), error = identity)
second <- tryCatch(wait(job), error = identity)
invisible(gc())
stopifnot(inherits(first, "thread_error"), thread_status(job) == "failed",
          grepl("mem.maxVSize()", conditionMessage(first), fixed = TRUE),
          inherits(second, "thread_error"), is.null(target$x),
          identical(wait(background(6L * 7L)), 42L),
          gc()["Vcells", "gc trigger"] <= limit * cell)
cat("PASS pressure-", mode, "-", young, "\n", sep = "")
