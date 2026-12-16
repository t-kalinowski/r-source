options(threads = 3L, threads.direct = TRUE, warn = 2)

measure <- function(input) {
    before <- gc(reset = TRUE)
    private <- numeric(500000L)
    private[[1L]] <- 42
    during <- gc(full = FALSE)
    x <- private[[1L]]
    private <- NULL
    after <- gc()
    reset <- gc(reset = TRUE)
    list(before, during, after, reset, x, input)
}
shared <- numeric(1000000L)
jobs <- lapply(1:3, function(i) background(measure, shared))
invisible(gc())
for (job in jobs) {
    result <- wait(job)
    before <- result[[1]]
    during <- result[[2]]
    after <- result[[3]]
    reset <- result[[4]]
    stopifnot(identical(rownames(before), c("Ncells", "Vcells")),
              identical(colnames(before), c("used", "(Mb)", "gc trigger", "(Mb)",
                                            "max used", "(Mb)")),
              before["Vcells", "used"] < length(shared),
              during["Vcells", "used"] >= 500000,
              after["Vcells", "used"] < 500000,
              after["Vcells", "max used"] >= 500000,
              reset["Vcells", "max used"] == reset["Vcells", "used"],
              identical(result[[5]], 42), identical(result[[6]], shared),
              thread_info(job)[["collections"]] >= 4,
              thread_info(job)[["peak_heap_bytes"]] >= 8 * 500000L,
              thread_info(job)[["peak_heap_bytes"]] < 8 * length(shared),
              thread_info(job)[["adopted_bytes"]] < 8 * 500000L)
}

identity_job <- background(identity, shared)
stopifnot(identical(wait(identity_job), shared),
          thread_info(identity_job)[["peak_heap_bytes"]] < 8 * length(shared),
          thread_info(identity_job)[["adopted_bytes"]] == 0)
result_job <- background(shared + 1)
stopifnot(identical(wait(result_job), shared + 1),
          thread_info(result_job)[["peak_heap_bytes"]] >= thread_info(result_job)[["adopted_bytes"]],
          thread_info(result_job)[["adopted_bytes"]] >= 8 * length(shared))

# The torture interval belongs to the invocation, even on a reused OS thread.
stress <- function(input, gap) {
    old <- gctorture2(gap)
    e <- new.env(parent = emptyenv())
    e$input <- input
    keep <- function(x = e$input) {
        gc()
        list(x, x[[1L]] + 1L)
    }
    ans <- lapply(1:4, function(i) keep())
    list(old, ans, e, keep)
}
cases <- list(stress, compiler::cmpfun(stress), stress)
jobs <- lapply(1:3, function(i) background(cases[[i]], 3:7, i))
invisible(gc())
for (job in jobs) {
    result <- wait(job)
    expected <- list(3:7, 4L)
    stopifnot(identical(result[[1]], 0L),
              identical(result[[2]], rep(list(expected), 4L)),
              identical(result[[3]]$input, 3:7), identical(result[[4]](), expected),
              thread_info(job)[["collections"]] > 4)
}
stopifnot(identical(gctorture2(0L), 0L))
options(threads = 1L)
stopifnot(identical(wait(background(gctorture(TRUE))), FALSE),
          identical(wait(background(gctorture2(0L))), 0L),
          thread_info()$snapshot_workers == 0L)
cat("Explicit worker collections, local peaks and allocation torture passed\n")
