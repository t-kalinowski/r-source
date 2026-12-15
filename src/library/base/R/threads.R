# Experimental native OS-thread evaluation. See ?background for the supported
# backend, capture semantics, and native-code policy.

background <- function(expr, envir = parent.frame(), shared = TRUE)
    .Internal(threadBackground(substitute(expr), envir, shared))

wait <- function(future) .Internal(threadWait(future))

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
    if (!length(X)) {
        answer <- vector("list", 0L)
        names(answer) <- names(X)
        return(answer)
    }
    # Keep a bounded number of captures alive even for a very long input.
    width <- getOption("threads", 2L)
    if (length(width) != 1L || is.na(width) || width < 1L || width > 8L ||
        width != as.integer(width))
        stop("options(threads=) must be an integer from 1 to 8")
    width <- as.integer(width)
    answer <- vector("list", length(X))
    names(answer) <- names(X)
    pending <- vector("list", min(width, length(X)))
    index <- seq_along(pending)
    launch <- function(i) {
        value <- X[[i]]
        background(FUN(value, ...))
    }
    for (i in index) pending[[i]] <- launch(i)
    next_index <- length(pending) + 1
    on.exit(for (f in pending) if (!is.null(f)) cancel(f), add = TRUE)
    while (length(pending)) {
        slot <- wait_any(pending)
        answer[index[[slot]]] <- list(wait(pending[[slot]]))
        if (next_index <= length(X)) {
            pending[[slot]] <- launch(next_index)
            index[[slot]] <- next_index
            next_index <- next_index + 1
        } else {
            pending <- pending[-slot]
            index <- index[-slot]
        }
    }
    answer
}

print.thread_future <- function(x, ...) {
    cat("<thread_future: ", thread_status(x), ">\n", sep = "")
    invisible(x)
}
