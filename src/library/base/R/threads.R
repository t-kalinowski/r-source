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
    width <- .Internal(threadPrepare(FUN, X))
    if (width == 1L) return(.Internal(lapply(X, FUN)))
    n <- length(X)

    # Amortize capture and scheduling while leaving several batches per
    # worker for load balancing. Bound both batch size and in-flight work.
    size <- min(256L, ceiling(n / (4 * width)))
    answer <- vector("list", n)
    names(answer) <- names(X)
    pending <- indices <- list()
    on.exit(for (f in pending) cancel(f))
    start <- 1
    while (start <= n || length(pending)) {
        if (start > n || length(pending) == width) {
            slot <- wait_any(pending)
            answer[indices[[slot]]] <- wait(pending[[slot]])
            if (start > n) {
                pending[[slot]] <- NULL
                indices[[slot]] <- NULL
                next
            }
        } else slot <- length(pending) + 1L
        at <- seq.int(start, min(start + size - 1, n))
        values <- X[at]
        pending[[slot]] <- background(lapply(values, FUN, ...))
        indices[[slot]] <- at
        start <- start + size
    }
    answer
}

print.thread_future <- function(x, ...) {
    cat("<thread_future: ", thread_status(x), ">\n", sep = "")
    invisible(x)
}
