options(threads = 1L, warn = 2L)
stopifnot(identical(wait(background(42L)), 42L))
kind <- commandArgs(TRUE)[[1L]]
stopifnot(kind %in% c("keep", "drop"))
block <- background(repeat {})
while (thread_status(block) == "queued") {}
cell <- 1048576 / 8
payload <- numeric(16 * cell)
payload[[1L]] <- 42
report <- gc()
limit <- ceiling(report["Vcells", "gc trigger"] / cell)
stopifnot(mem.maxVSize(limit) == limit)
cells <- as.integer((limit + 8) * cell - report["Vcells", "used"])
worker <- function(payload, cells) {
    value <- numeric(cells)
    value[[1L]] <- payload[[1L]]
    value
}
job <- background(worker, payload, cells)
# The input must remain available until the worker reads it. When
# only the call holds it, its storage can make room for the answer.
if (kind == "drop") rm(payload)
invisible(gc())
stopifnot(cancel(block))
first <- tryCatch(wait(job), error = identity)
if (kind == "drop") {
    stopifnot(length(first) == cells, identical(first[[1L]], 42))
} else {
    stopifnot(inherits(first, "thread_error"),
              grepl("mem.maxVSize()", conditionMessage(first), fixed = TRUE))
}
stopifnot(gc()["Vcells", "gc trigger"] <= limit * cell,
          identical(wait(background(42L)), 42L))
cat("PASS input-", kind, "\n", sep = "")
