options(threads = 2L, warn = 2L)
mode <- commandArgs(TRUE)[[1L]]
stopifnot(mode %in% c("single", "combined", "spare", "node"))
stopifnot(identical(wait(background(42L)), 42L))
cell <- 1048576 / 8
report <- gc()
if (mode == "node") {
    limit <- report["Ncells", "gc trigger"]
    stopifnot(mem.maxNSize(limit) == limit)
    key <- "Ncells"
    size <- limit
    value <- tryCatch(mtlapply(1L, function(i) {
        x <- NULL
        for (i in seq_len(as.integer(limit + 10000L))) x <- list(x)
        x
    }), error = identity)
} else {
    limit <- ceiling(report["Vcells", "gc trigger"] / cell)
    stopifnot(mem.maxVSize(limit) == limit)
    key <- "Vcells"
    size <- limit * cell
    if (mode == "combined") keep <- numeric(16 * cell)
    if (mode != "single") {
        dead <- numeric(24 * cell)
        rm(dead)
    }
    quantity <- if (mode == "combined") limit - 8 else limit + 8
    value <- tryCatch(mtlapply(as.integer(quantity * cell), numeric), error = identity)
}
invisible(gc())
stopifnot(inherits(value, "error"), identical(wait(background(42L)), 42L))
invisible(gc())
stopifnot(gc()[key, "gc trigger"] <= size)
cat("PASS map-", mode, "\n", sep = "")
