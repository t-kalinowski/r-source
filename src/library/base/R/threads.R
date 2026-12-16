# Experimental native OS-thread evaluation. See ?background for the supported
# backend, capture semantics, and native-code policy.

background <- function(expr, ..., envir = parent.frame(), shared = TRUE)
    .Internal(threadBackground(substitute(expr), envir, shared, list(...)))

wait <- function(future) .Internal(threadWait(future))

# Keep user handlers inside the evaluation boundary. A condition returned
# as data has no failure message. The inner list is cached by wait().
.thread_eval <- function(expr) {
    failure <- NULL
    warnings <- list()
    result <- withVisible(tryCatch(
        withCallingHandlers(expr, warning = function(w) {
            warnings[[length(warnings) + 1L]] <<- w
            tryInvokeRestart("muffleWarning")
        }),
        error = function(e) {
            failure <<- conditionMessage(e)
            class(e) <- c("thread_error", class(e))
            e
        }
    ))
    list(failure, list(result$value, warnings, result$visible))
}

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
    pending <- new.env(parent = emptyenv())
    add <- function(future, data = future) {
        force(data)
        key <- as.character(.Internal(threadWatch(handle, future)))
        item <- pending[[key]]
        pending[[key]] <- list(future, c(item[[2L]], list(data)))
        invisible(NULL)
    }
    poll <- function() {
        if (!length(pending)) return(list())
        keys <- as.character(.Internal(threadReady(handle)))
        if (!length(keys)) return(list())
        ready <- lapply(keys, function(key) pending[[key]][[2L]])
        rm(list = keys, envir = pending)
        unlist(ready, recursive = FALSE, use.names = FALSE)
    }
    list(fd = attr(handle, "fd"), add = add, poll = poll,
         pending = function() length(pending))
}

# Use the same scheduler edges as ordinary calls to wait() in background().
# A continuation also inherits its predecessor's input sharing policy.
then <- function(future, FUN, ...) {
    .thread_dependency_fun <- match.fun(FUN)
    .Internal(threadThen(future, quote({
        .thread_dependency_value <- wait(future)
        .thread_dependency_fun(.thread_dependency_value, ...)
    }), environment(), .thread_dependency_fun, quote(list(...))))
}

mtlapply <- function(X, FUN, ...) {
    FUN <- match.fun(FUN)
    if (!is.vector(X) || is.object(X)) X <- as.list(X)
    width <- .Internal(threadPrepare(FUN, X))
    if (width == 1L) return(.Internal(lapply(X, FUN)))
    n <- length(X)

    # Capture X, FUN and ... together once. Batches share the snapshot
    # but have their own evaluation frames, promises and cancellation.
    size <- ceiling(n / (4 * width))
    labels <- names(X)
    pending <- .Internal(threadMap(quote(.Internal(threadLapply(
        .thread_values, FUN, .thread_offset, .thread_count, ...
    ))), environment(), X, size))
    on.exit(for (f in pending) cancel(f))
    slots <- seq_along(pending)
    parts <- vector("list", length(pending))
    while (length(pending)) {
        slot <- wait_any(pending)
        # [[<- checks the entire RHS for cycles and would force lazy lists.
        parts[slots[[slot]]] <- list(wait(pending[[slot]]))
        pending[[slot]] <- NULL
        slots <- slots[-slot]
    }
    .Internal(threadCombine(parts, labels))
}

print.thread_future <- function(x, ...) {
    cat("<thread_future: ", thread_status(x), ">\n", sep = "")
    invisible(x)
}
