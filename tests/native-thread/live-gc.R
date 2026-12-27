options(threads = 3L, warn = 2)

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
initial <- gc(reset = TRUE)
scratch <- numeric(4L * length(shared))
invisible(gc())
rm(scratch)
peak <- gc()["Vcells", "max used"]

# A worker sees the caller's memory and can reset the caller's peak.
messages <- capture.output(
    reset <- wait(background(gc(verbose = TRUE, reset = TRUE))),
    type = "message")
stopifnot(reset["Vcells", "used"] >= length(shared),
          reset["Vcells", "used"] < initial["Vcells", "used"] + length(shared),
          all(reset[, "used"] == reset[, "max used"]),
          gc()["Vcells", "max used"] < peak,
          all(startsWith(messages[2:3], sprintf("%.1f ", reset[, 2L]))))

# Run once in isolation to distinguish reclamation from another job's
# allocations, then exercise simultaneous reports and resets.
check <- function(job, alone) {
    result <- wait(job)
    before <- result[[1]]
    during <- result[[2]]
    after <- result[[3]]
    reset <- result[[4]]
    stopifnot(identical(rownames(before), c("Ncells", "Vcells")),
              identical(colnames(before), c("used", "(Mb)", "gc trigger", "(Mb)",
                                            "max used", "(Mb)")),
              before["Vcells", "used"] >= length(shared),
              during["Vcells", "used"] >= length(shared) + 500000,
              after["Vcells", "used"] >= length(shared),
              after["Vcells", "max used"] >= after["Vcells", "used"],
              reset["Vcells", "max used"] == reset["Vcells", "used"],
              identical(result[[5]], 42), identical(result[[6]], shared),
              thread_info(job)[["collections"]] >= 4,
              thread_info(job)[["peak_heap_bytes"]] >= 8 * 500000L,
              thread_info(job)[["peak_heap_bytes"]] < 8 * length(shared))
    if (alone)
        stopifnot(during["Vcells", "used"] >= before["Vcells", "used"] + 500000,
                  after["Vcells", "used"] < before["Vcells", "used"] + 500000,
                  after["Vcells", "max used"] >= during["Vcells", "used"])
}
check(background(measure, shared), TRUE)
jobs <- lapply(1:3, function(i) background(measure, shared))
invisible(gc())
for (job in jobs) check(job, FALSE)

# A collection requested by a child must include the suspended caller's
# private vector, counted only once through both of its live references.
options(threads = 1L)
snapshot <- gc()[, "used"]
parent <- background({
    x <- numeric(1000000L)
    y <- x
    report <- wait(background(gc()))
    list(report, x[[1L]], y[[1L]])
})
child_report <- wait(parent)
delta <- child_report[[1L]]["Vcells", "used"] - snapshot[["Vcells"]]
stopifnot(delta >= 1000000L, delta < 2000000L,
          identical(child_report[2:3], list(0, 0)))

# The requester holds the only slot at width one. At width two the
# peer has a slot but needs the session to collect. Keep the finalizer
# key alive until both jobs are in place, then let the requester collect.
for (width in 1:2) {
    options(threads = width)
    gate <- new.env(parent = emptyenv())
    release <- FALSE
    answer <- NULL
    requester <- background({ while (!is.null(gate)) {} ; gc() })
    while (thread_status(requester) == "queued") thread_poll()
    peer <- background({ while (!release) {} ; gc() ; 42L })
    if (width == 1L) stopifnot(thread_status(peer) == "queued")
    else while (thread_status(peer) == "queued") thread_poll()
    reg.finalizer(gate, function(x) {
        release <<- TRUE
        answer <<- wait(peer)
    })
    invisible(gc())
    gate <- NULL
    if (width == 2L) while (!resolved(requester)) thread_poll()
    invisible(wait(requester))
    stopifnot(thread_info(requester)[["collections"]] >= 1,
              identical(answer, 42L))
}
options(threads = 3L)

identity_job <- background(identity, shared)
stopifnot(identical(wait(identity_job), shared),
          thread_info(identity_job)[["peak_heap_bytes"]] < 8 * length(shared))
result_job <- background(shared + 1)
stopifnot(identical(wait(result_job), shared + 1),
          thread_info(result_job)[["peak_heap_bytes"]] >= 8 * length(shared))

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
          identical(wait(background(gctorture2(0L))), 0L))
cat("Explicit worker collections, shared peaks and allocation torture passed\n")
