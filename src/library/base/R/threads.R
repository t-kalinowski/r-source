# Experimental native OS-thread evaluation. See ?background for the supported
# backend, capture semantics, and native-code policy.

background <- function(expr, envir = parent.frame(), shared = TRUE)
    .Internal(threadBackground(substitute(expr), envir, shared))

wait <- function(future) .Internal(threadWait(future))

# Keep user handlers inside the evaluation boundary. A condition returned
# as data has no failure message. The inner list is cached by wait().
.thread_eval <- function(expr) {
    failure <- NULL
    warnings <- list()
    value <- tryCatch(
        withCallingHandlers(expr, warning = function(w) {
            warnings[[length(warnings) + 1L]] <<- w
            tryInvokeRestart("muffleWarning")
        }),
        error = function(e) {
            failure <<- conditionMessage(e)
            class(e) <- c("thread_error", class(e))
            e
        }
    )
    list(failure, list(value, warnings))
}

resolved <- function(future) .Internal(threadResolved(future))

cancel <- function(future) .Internal(threadCancel(future))

wait_any <- function(futures) .Internal(threadWaitAny(futures))

thread_status <- function(future) .Internal(threadStatus(future))

thread_event_fd <- function(future = NULL) .Internal(threadEventFd(future))

thread_poll <- function() invisible(.Internal(threadPoll()))

thread_info <- function(future = NULL) .Internal(threadInfo(future))

# Dependencies are scheduled in the pool, without occupying a worker that is
# waiting for its predecessor. The predecessor value is installed by the bridge
# in the new job's private evaluation frame.
then <- function(future, FUN, ...) {
    .thread_dependency_fun <- match.fun(FUN)
    .Internal(threadThen(future,
        quote(.thread_dependency_fun(.thread_dependency_value, ...)),
        environment()))
}

mtlapply <- function(X, FUN, ...) {
    FUN <- match.fun(FUN)
    if (!is.vector(X) || is.object(X)) X <- as.list(X)
    width <- getOption("threads", 2L)
    if (is.object(width) || !is.numeric(width) || length(width) != 1L ||
        is.na(width) || width < 1L || width > 8L ||
        width != as.integer(width))
        stop("options(threads=) must be an integer from 1 to 8")
    n <- length(X)
    if (width == 1L || !n) return(.Internal(lapply(X, FUN)))
    FUN <- .Internal(threadPrepare(FUN))

    # Amortize capture and scheduling while leaving several batches per
    # worker for load balancing. Bound both batch size and in-flight work.
    size <- min(256L, ceiling(n / (4 * width)))
    answer <- vector("list", n)
    names(answer) <- names(X)
    pending <- vector("list", min(width, n))
    starts <- 1 + size * (seq_along(pending) - 1)
    batch <- function(start) seq.int(start, min(start + size - 1, n))
    launch <- function(start) {
        values <- X[batch(start)]
        background(lapply(values, FUN, ...))
    }
    on.exit(for (f in pending) if (!is.null(f)) cancel(f), add = TRUE)
    for (i in seq_along(pending)) pending[[i]] <- launch(starts[[i]])
    next_start <- 1 + size * length(pending)
    while (length(pending)) {
        slot <- wait_any(pending)
        answer[batch(starts[[slot]])] <- wait(pending[[slot]])
        if (next_start <= n) {
            pending[[slot]] <- launch(next_start)
            starts[[slot]] <- next_start
            next_start <- next_start + size
        } else {
            pending <- pending[-slot]
            starts <- starts[-slot]
        }
    }
    answer
}

print.thread_future <- function(x, ...) {
    cat("<thread_future: ", thread_status(x), ">\n", sep = "")
    invisible(x)
}
