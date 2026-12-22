# Run with the separate instrumented build from the repository root.
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L, nzchar(Sys.getenv("STUDY_COUNTS")))
out <- normalizePath(args[1L], mustWork = TRUE)
root <- getwd()
evidence <- file.path(root, "tests/native-thread/evidence")
study <- file.path(evidence, "2026-12-22-atomic-refcount")
borrow <- file.path(evidence, "2026-12-22-bb17e60372/repeat-borrow.R")
run <- function(script, ...) {
    cmd <- c("-c", "0-5", file.path(R.home("bin"), "Rscript"), "--vanilla", script, ...)
    stopifnot(system2("taskset", shQuote(cmd)) == 0L)
}

setwd(out)
samples <- lapply(c("serial", "caller", as.character(1:5)), function(lane) {
    path <- tempfile()
    run(file.path(study, "measure.R"), root, lane, "3", path, R.home())
    x <- read.csv(path)
    names(x)[names(x) == "main_plain"] <- "unmarked"
    names(x)[names(x) == "worker_plain"] <- "shared"
    data.frame(lane, x)
})
counts <- do.call(rbind, samples)
stopifnot(nrow(counts) == 162L)
write.csv(counts, "counts.csv", quote = FALSE, row.names = FALSE)
repeated <- lapply(1:6, function(run_id) {
    run(borrow)
    data.frame(run_id, read.csv("repeat.csv"))
})
write.csv(do.call(rbind, repeated), "repeats.csv", quote = FALSE, row.names = FALSE)
