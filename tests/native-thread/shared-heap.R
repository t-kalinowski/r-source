# A full collection can see all three allocation areas even when the
# only references to the workers' vectors are in their private frames.
options(threads = 3L, warn = 2)
invisible(compiler::enableJIT(0L))
release <- FALSE
gate <- background({ while (!release) {}; TRUE })
hold <- function(input, gate) {
    v <- input + 1
    cells <- vector("pairlist", 16384L)
    invisible(gc())
    wait(gate)
    stopifnot(length(cells) == 16384L, identical(v, input + 1))
    v
}
n <- 524288L
input <- rep(2, n)
initial <- gc()[, "used"]
jobs <- lapply(1:2, function(i) background(hold, input, gate))
parked <- function(job) thread_info(job)[["waiting"]] == 1
while (!all(vapply(jobs, parked, FALSE))) {
    stopifnot(!any(vapply(jobs, resolved, FALSE)))
    thread_poll()
}
messages <- capture.output(during <- gc(verbose = TRUE), type = "message")
stopifnot(all(startsWith(messages[2:3], sprintf("%.1f ", during[, 2L]))))
extra <- during[, "used"] - initial
stopifnot(extra[["Vcells"]] >= 2 * n, extra[["Vcells"]] < 3 * n,
          extra[["Ncells"]] >= 2 * 16384, all(during[, "max used"] >= during[, "used"]))
release <- TRUE
results <- lapply(jobs, wait)
rm(jobs, gate)
kept <- gc()[, "used"] - initial
stopifnot(kept[["Vcells"]] >= 2 * n, kept[["Vcells"]] < 3 * n,
          identical(results, list(input + 1, input + 1)))
rm(results)
stopifnot(gc()["Vcells", "used"] - initial[["Vcells"]] < n)
cat("Joint collection accounts for private data and shared references once\n")
