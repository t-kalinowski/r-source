# Native thread evaluation. See ?background for the supported operations.
background <- function(expr, ..., envir = parent.frame())
    .Internal(threadBackground(substitute(expr), envir, list(...)))

wait <- function(future) .Internal(threadWait(future))

resolved <- function(future) .Internal(threadResolved(future))

cancel <- function(future) .Internal(threadCancel(future))

wait_any <- function(futures) .Internal(threadWaitAny(futures))

thread_status <- function(future) .Internal(threadStatus(future))

thread_event_fd <- function(future = NULL) .Internal(threadEventFd(future))

thread_poll <- function() invisible(.Internal(threadPoll()))

thread_info <- function(future = NULL) .Internal(threadInfo(future))

# Multiplex independent, one-shot subscriptions on a single readable fd.
# The set keeps futures alive for precisely as long as it watches them.
thread_events <- function() {
    handle <- .Internal(threadEvents())
    add <- function(future, data = future) {
        force(data)
        invisible(.Internal(threadWatch(handle, future, data)))
    }
    list(fd = attr(handle, "fd"), add = add,
         poll = function() .Internal(threadReady(handle)),
         pending = function() .Internal(threadPending(handle)))
}

then <- function(future, FUN, ...)
    .Internal(threadThen(future, match.fun(FUN), list(...)))

mtlapply <- function(X, FUN, ...) {
    FUN <- match.fun(FUN)
    if (!is.vector(X) || is.object(X)) X <- as.list(X)
    width <- .Internal(threadPrepare(FUN, X))
    if (width == 1L) return(.Internal(threadLapply(X, FUN)))
    .Internal(threadMap(quote(.Internal(threadLapply(X, FUN))),
                        environment(), X, names(X)))
}

print.thread_future <- function(x, ...) {
    cat("<thread_future: ", thread_status(x), ">\n", sep = "")
    invisible(x)
}
