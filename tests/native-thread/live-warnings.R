options(threads.direct = TRUE, threads = 3L, warn = 2)

# libRmath code calls Rf_warning through the public entry point, even
# when it was invoked by a primitive inside the direct evaluator.
precision <- function(x) {
    tryCatch(lgamma(x), warning = function(w) conditionMessage(w))
}
near_pole <- -11 + 1e-12
expected <- precision(near_pole)
stopifnot(is.character(expected),
          identical(wait(background(precision, near_pole)), expected),
          identical(mtlapply(rep(near_pole, 9L), precision), rep(list(expected), 9L)))

seen <- list()
observe <- function(expr) {
    withCallingHandlers(expr, warning = function(w) {
        seen[[length(seen) + 1L]] <<- w
        invokeRestart("muffleWarning")
    })
}

# Handled warnings stay on the worker. The session receives the others in
# order, once, even when a calling handler waits again on the same job.
options(warn = 0L)
report <- function(i) {
    suppressWarnings(warning("local"))
    warning("first ", i)
    suppressWarnings(sqrt(-1))
    sqrt(-1)
    invisible(NULL)
}
for (fn in list(report, compiler::cmpfun(report))) {
    seen <- list()
    f <- background(fn, 3L)
    invisible(gc())
    value <- withCallingHandlers(withVisible(wait(f)), warning = function(w) {
        stopifnot(identical(withVisible(wait(f)), withVisible(invisible(NULL))))
        seen[[length(seen) + 1L]] <<- w
        invokeRestart("muffleWarning")
    })
    stopifnot(identical(value, withVisible(invisible(NULL))),
              length(seen) == 2L, inherits(seen[[1]], "simpleWarning"),
              identical(conditionMessage(seen[[1]]), "first 3"),
              grepl("NaNs", conditionMessage(seen[[2]])),
              is.null(wait(f)), identical(thread_status(f), "succeeded"))
}

seen <- list()
f <- background({ warning("before"); stop("failed") })
problem <- tryCatch(observe(wait(f)), error = identity)
stopifnot(inherits(problem, "thread_error"), identical(conditionMessage(problem), "failed"),
          length(seen) == 1L, identical(conditionMessage(seen[[1L]]), "before"))

# Apply the session's warning policy on delivery. A consumer receives the
# value without consuming or replaying its predecessor's warnings.
f <- background({ warning("strict"); 7L })
stopifnot(identical(wait(then(f, identity)), 7L))
options(warn = 2L)
problem <- tryCatch(wait(f), error = identity)
stopifnot(inherits(problem, "error"), grepl("strict", conditionMessage(problem)),
          identical(wait(f), 7L))

stopifnot(identical(wait(background(getOption("warn"))), 2L))
promoted <- tryCatch(wait(background(warning("at source"))), thread_error = identity)
stopifnot(inherits(promoted, "thread_error"),
          identical(conditionMessage(promoted), "(converted from warning) at source"))
options(warn = 0L)
seen <- list()
out <- observe(mtlapply(1:8, function(i) { warning("item ", i); i }))
stopifnot(identical(out, as.list(1:8)),
          identical(sort(vapply(seen, conditionMessage, "")), paste0("item ", 1:8)))

# Each change affects the session. Run the two policies in sequence to
# ensure each computation sees its own update until it restores the old value.
policy <- function(mode) {
    old <- options(warn = mode)
    on.exit(options(old))
    from_r <- tryCatch({ warning("in R"); TRUE }, error = conditionMessage)
    from_c <- tryCatch(log(-1), error = conditionMessage)
    handled <- tryCatch(warning("catch"), warning = conditionMessage)
    current <- getOption("warn")
    options(old)
    list(old, from_r, from_c, handled, current, options("warn"))
}
strict <- wait(background(policy, 2L))
quiet <- wait(background(policy, -1L))
stopifnot(identical(strict[[1L]], list(warn = 0L)),
          grepl("converted from warning", strict[[2L]], fixed = TRUE),
          grepl("converted from warning", strict[[3L]], fixed = TRUE),
          identical(strict[[4L]], "catch"), identical(strict[[5L]], 2L),
          identical(strict[[6L]], strict[[1L]]),
          identical(quiet, list(list(warn = 0L), TRUE, NaN, "catch", -1L,
                                list(warn = 0L))),
          identical(getOption("warn"), 0L))

nest <- function() {
    old <- options(warn = 2L)
    nested <- function() {
        local <- options(warn = -1L)
        on.exit(options(local))
        stop("nested")
    }
    invisible(tryCatch(nested(), error = identity))
    strict <- options()$warn
    muted <- suppressWarnings(log(-1))
    converted <- tryCatch(warning(simpleWarning("custom")), error = conditionMessage)
    options(old)
    list(strict, muted, converted, options()$warn)
}
stopifnot(identical(wait(background(nest)),
                    list(2L, NaN, "(converted from warning) custom", 0L)))

# The result has no private pages of its own. Its warning must still
# survive worker collections, a joint collection and publication.
retain <- function(e, n) {
    warning("retained")
    while (!release) {}
    for (i in seq_len(n)) tmp <- list(i, i)
    e
}
e <- new.env()
release <- TRUE
control <- background(retain, e, 1L)
stopifnot(identical(observe(wait(control)), e))
seen <- list()
release <- FALSE
f <- background(retain, e, 50000L)
while (!resolved(f) && thread_info(f)[["lookups"]] <= thread_info(control)[["lookups"]])
    thread_poll()
stopifnot(!resolved(f))
invisible(gc())
release <- TRUE
stopifnot(identical(observe(wait(f)), e), thread_info(f)[["collections"]] > 0,
          length(seen) == 1L, identical(conditionMessage(seen[[1L]]), "retained"))
cat("Local warning handlers, restarts and first-wait delivery passed\n")
