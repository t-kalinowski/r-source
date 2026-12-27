library(threadpolicy)
options(threads = 1L, warn = 2)

# Submit inside the same native frame that will sleep. The worker has
# no chance to ask for 'value' before that frame begins its idle section.
fd <- thread_event_fd()
thread_poll()
value <- 42L
read <- function() value
job <- native_idle(fd, function() {
    f <- background(read)
    stopifnot(thread_status(f) == "queued")
    f
})
thread_poll()
stopifnot(identical(wait(job), 42L), thread_info(job)[["lookups"]] > 0,
          thread_info(job)[["session_requests"]] == 0)

# A child may need two trips to the caller, first to find a binding and
# then to request its supplied argument. Each must wake the idle host.
answer <- mtlapply(1L, function(i, y) {
    child <- NULL
    job <- native_idle(fd, function() {
        child <<- background(y)
        thread_poll()
        child
    }, function() {
        thread_poll()
        resolved(child)
    })
    wait(job)
}, y = wait(background(42L)))
stopifnot(identical(answer, list(42L)))

# Reading an option no longer wakes the host. Removing it returns its
# old value and drops its sole reference in the same call. Collect
# before the parked worker can read that reply.
pack <- function(fun, remove) fun(remove(worker.payload = NULL))
for (compiled in c(FALSE, TRUE)) {
    fn <- if (compiled) compiler::cmpfun(pack) else pack
    finalized <- FALSE
    payload <- new.env(parent = emptyenv())
    payload$id <- 42L
    reg.finalizer(payload, function(e) finalized <<- TRUE)
    options(worker.payload = payload)
    rm(payload)
    before <- thread_info()$joint_collections
    hosted <- native_idle(fd, function() {
        job <<- background(fn, list, options)
        thread_poll()
        job
    }, function() {
        thread_poll()
        if (resolved(job)) return(TRUE)
        stopifnot(thread_info(job)[["lookups"]] == 1,
                  is.null(getOption("worker.payload")))
        invisible(gc())
        stopifnot(!finalized)
        FALSE
    }, collect = TRUE)
    result <- wait(hosted)
    info <- thread_info(hosted)
    # options itself is compiled. Compiling pack also emits bytecode
    # for the call and its argument.
    stopifnot(is.null(getOption("worker.payload")), !finalized,
              identical(result[[1L]]$worker.payload$id, 42L), info[["session_requests"]] == 1,
              info[["bytecode"]] == if (compiled) 3L else 1L,
              info[["peak_heap_bytes"]] > 0,
              thread_info()$joint_collections >= before + 3L)
    rm(job, hosted, result)
    invisible(gc())
    thread_poll()
    invisible(gc())
    stopifnot(finalized)
}

# Reading weight on each iteration adds 4,096 lookups. None of them
# should wake a host sleeping in poll().
weight <- 2
lexical <- function(n) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
supplied <- function(n, weight) {
    total <- 0
    for (i in seq_len(n)) total <- total + weight
    total
}
check_host <- function(fn, ...) {
    control <- background(fn, 4096L, ...)
    stopifnot(identical(wait(control), 8192))
    job <- NULL
    hosted <- native_idle(fd, function() {
        job <<- background(fn, 4096L, ...)
        thread_poll()
        job
    }, function() {
        thread_poll()
        resolved(job)
    })
    stopifnot(identical(wait(hosted), 8192))
    info <- thread_info(hosted)
    stopifnot(info[["lookups"]] == thread_info(control)[["lookups"]],
              info[["session_requests"]] == 0)
    info[["lookups"]]
}
stopifnot(check_host(lexical) - check_host(supplied, weight) == 4096L)

# After the first lookup the worker holds read permission for the rest
# of this call. Both reads count, but only the first needs dispatch.
twice <- compiler::cmpfun(function() value + value)
job <- native_idle(fd, function() {
    f <- background(twice)
    stopifnot(thread_status(f) == "queued")
    f
})
thread_poll()
stopifnot(identical(wait(job), 84L))
info <- thread_info(job)
stopifnot(info[["lookups"]] == 2, info[["requests"]] == 2,
          info[["session_requests"]] == 0, info[["timed_requests"]] == 1,
          info[["request_seconds"]] == info[["first_request_seconds"]])

# A package or kernel may wrap the loop itself in a native callback.
# The blocked stack cannot use a pointer in that enclosing frame.
job <- NULL
later <- native_callback(function() {
    native_idle(fd, function() job <<- background(read), function() {
        thread_poll()
        resolved(job)
    })
    stopifnot(identical(wait(job), 42L))
    f <- background(read)
    stopifnot(thread_status(f) == "queued")
    f
})
stopifnot(identical(wait(later), 42L))

# The host holds neither producer handle. The reader and parent
# occupy both slots, so the sibling must wait for publication.
# Ask the host for a turn with a write. Simply reading 'released'
# cannot wake poll(). Release the parent only after wait_any() parks.
options(threads = 2L)
invisible(compiler::enableJIT(0L))
produce <- function(x) {
    while (!released) requested <<- TRUE
    list(x)
}
select <- function(jobs) {
    i <- wait_any(jobs)
    list(i, wait(jobs[[i]]))
}
finish <- function(x) list(index = x[[1L]], value = x[[2L]][[1L]])
for (fn in list(select, compiler::cmpfun(select))) {
    requested <- FALSE
    released <- FALSE
    payload <- new.env(parent = emptyenv())
    events <- thread_events()
    chain <- native_idle(fd, function() {
        parent <- background(produce, payload)
        sibling <- then(parent, identity)
        reader <<- background(fn, list(sibling, parent))
        child <- then(reader, finish)
        events$add(child, "child")
        thread_poll()
        child
    }, function() {
        thread_poll()
        if (!released) {
            stopifnot(!resolved(reader))
            if (!requested || !thread_info(reader)[["waiting"]]) return(FALSE)
            stopifnot(!native_readable(events$fd), events$pending() == 1L)
            released <<- TRUE
        }
        native_readable(events$fd)
    }, collect = TRUE)
    stopifnot(requested, released, resolved(reader), resolved(chain),
              identical(events$poll(), list("child")),
              identical(wait(chain), list(index = 2, value = payload)))
}
cat("Idle host waits restore nested native pauses\n")
