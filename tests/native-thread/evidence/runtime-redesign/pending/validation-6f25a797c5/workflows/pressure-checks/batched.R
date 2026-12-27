options(threads = 1L, warn = 2L)
mode <- commandArgs(TRUE)[[1L]]
stopifnot(mode %in% c("single", "pair", "alias", "dropped"))
stopifnot(identical(wait(background(42L)), 42L))
cell <- 1048576 / 8
limit <- ceiling(gc()["Vcells", "gc trigger"] / cell)
stopifnot(mem.maxVSize(limit) == limit)
block <- background(repeat {})
while (thread_status(block) == "queued") {}
if (mode == "single") {
    initial <- background(vector, "double", as.integer((limit + 8) * cell))
    other <- background(vector, "double", as.integer(8 * cell))
    failed <- initial
    kept <- other
    expected <- 8 * cell
} else if (mode == "pair") {
    initial <- background(vector, "double", as.integer(limit * cell / 2))
    other <- background(vector, "double", as.integer(limit * cell / 2))
    failed <- other
    kept <- initial
    expected <- limit * cell / 2
} else {
    input <- numeric(16 * cell)
    initial <- background(vector, "double", as.integer((limit - 8) * cell))
    other <- background(identity, input)
    if (mode == "alias") {
        # The caller still needs this input. Keeping another reference
        # to it costs no additional vector storage.
        failed <- initial
        kept <- other
        expected <- 16 * cell
    } else {
        # Only the second answer retains it. The completed call no
        # longer holds the vector, so the first answer fits.
        rm(input)
        failed <- other
        kept <- initial
        expected <- (limit - 8) * cell
    }
}
third <- background(function(i) i, 42L)
last <- background(repeat {})
# During replacement the session defers publication. With one worker,
# starting last means all three preceding answers await publication.
x <- c(1, 2, 3)
withCallingHandlers(x[1:3] <- c(7, 8), warning = function(w) {
    stopifnot(cancel(block))
    while (is.na(thread_info(last)[["worker"]])) {}
    invisible(gc())
    stopifnot(!resolved(initial), !resolved(other), !resolved(third))
    stopifnot(cancel(last))
    invokeRestart("muffleWarning")
})
thread_poll()
if (mode == "alias") stopifnot(identical(wait(kept), input))
stopifnot(identical(thread_status(failed), "failed"), length(wait(kept)) == expected,
          identical(wait(third), 42L), identical(wait(background(42L)), 42L),
          gc()["Vcells", "gc trigger"] <= limit * cell)
err <- tryCatch(wait(failed), error = identity)
stopifnot(inherits(err, "thread_error"),
          grepl("mem.maxVSize()", conditionMessage(err), fixed = TRUE))
cat("PASS batched-", mode, "\n", sep = "")
