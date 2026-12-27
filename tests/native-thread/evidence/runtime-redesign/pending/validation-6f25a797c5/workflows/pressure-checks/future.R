options(threads = 1L, warn = 2L)
kind <- commandArgs(TRUE)[[1L]]
stopifnot(kind %in% c("single", "combined", "spare", "node"))
stopifnot(identical(wait(background(42L)), 42L))
cells <- 1048576 / 8
report <- gc()
if (kind == "node") {
    limit <- report["Ncells", "gc trigger"]
    stopifnot(mem.maxNSize(limit) == limit)
    job <- background({
        x <- NULL
        for (i in seq_len(as.integer(limit + 10000L))) x <- list(x)
        x
    })
    key <- "Ncells"
    size <- limit
} else {
    limit <- ceiling(report["Vcells", "gc trigger"] / cells)
    stopifnot(mem.maxVSize(limit) == limit)
    # The combined case exceeds the limit only with the retained vector.
    if (kind == "combined") keep <- numeric(16 * cells)
    mb <- if (kind == "combined") limit - 8 else limit + 8
    if (kind != "single") {
        dead <- numeric(24 * cells)
        rm(dead)
    }
    job <- background(numeric, as.integer(mb * cells))
    key <- "Vcells"
    size <- limit * cells
}
first <- tryCatch(wait(job), error = identity)
second <- tryCatch(wait(job), error = identity)
dependent <- tryCatch(wait(then(job, length)), error = identity)
invisible(gc())
stopifnot(identical(thread_status(job), "failed"), inherits(first, "thread_error"),
          inherits(second, "thread_error"), inherits(dependent, "thread_dependency_error"),
          gc()[key, "gc trigger"] <= size, identical(wait(background(42L)), 42L))
cat("PASS future-", kind, "\n", sep = "")
