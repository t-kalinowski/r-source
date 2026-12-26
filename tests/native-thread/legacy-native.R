options(threads = 3L, warn = 2)
library(threadpolicy)
roundtrip <- getDLLRegisteredRoutines("threadpolicy")$.Call$native_roundtrip

call <- function(i) {
    local <- rep(i, 50L)
    result <- .Call(roundtrip, environment(), function(x) {
        gc()
        x + local
    }, local)
    list(result[[1L]], result[[2L]], local)
}
# The default supports DLLs tied to the OS thread on which R loaded
# them. The callback must still see the worker's calling environment.
expected <- function(i) list(TRUE, rep(i + i, 50L), rep(i, 50L))
stopifnot(isTRUE(call(1L)[[1L]]))

# An unmodified native routine can need the host OS thread for just the
# call. Once it returns, let another worker finish before this one exits.
gate <- new.env(parent = emptyenv())
other <- background({
    gate$ready <- TRUE
    while (is.null(gate$value)) {}
    gate$value
})
while (!isTRUE(gate$ready)) {}
job <- background({
    answer <- call(10L)
    gate$value <- answer
    wait(other)
})
stopifnot(identical(wait(job), expected(10L)),
          thread_info(job)[["exclusive"]] == 1,
          thread_info(job)[["promoted"]] == 0)

# A DLL may preserve a value in its own static storage. Another call can
# reach it before the first worker finishes, without any R assignment
# publishing the object. Both invocations must use the same environment.
save <- getDLLRegisteredRoutines("threadpolicy")$.Call$native_saved
has_saved <- getDLLRegisteredRoutines("threadpolicy")$.Call$native_has_saved
gate <- new.env(parent = emptyenv())
owner <- background({
    e <- new.env(parent = emptyenv())
    e$x <- 42L
    .Call(save, e)
    while (!isTRUE(gate$done)) {}
    e$x
})
while (!.Call(has_saved)) {}
job <- background({
    e <- .Call(save, NULL)
    gc()
    e$x <- e$x + 1L
    gate$done <- TRUE
    e
})
value <- wait(job)
stopifnot(identical(wait(owner), 43L), identical(value$x, 43L),
          thread_info(job)[["promoted"]] == 0)

for (fn in list(call, compiler::cmpfun(call))) {
    job <- background(fn, 10L)
    stopifnot(identical(wait(job), expected(10L)),
              thread_info(job)[["exclusive"]] == 1,
              thread_info(job)[["native_calls"]] == 1)
    stopifnot(identical(mtlapply(1:12, fn), lapply(1:12, expected)))
}

# A fresh reply can be the only reference to its vector while the
# worker is parked and a different callback collects on the host.
reply <- function(i) native_callback(function() {
    invisible(gc())
    list(i, rep.int(i, 4096L))
})
stopifnot(identical(mtlapply(1:24, reply),
                    lapply(1:24, function(i) list(i, rep.int(i, 4096L)))))

# A callback can catch errors and re-enter R. An uncaught error releases
# the interpreter even when a handler unwinds the native call.
test <- function(x) native_callback(function() {
    if (x == 3L) stop("inside callback")
    native_callback(function() x + 1L)
})
stopifnot(identical(wait(background(test, 2L)), 3L))
err <- tryCatch(wait(background(test, 3L)), error = identity)
stopifnot(inherits(err, "thread_error"), conditionMessage(err) == "inside callback",
          identical(wait(background(tryCatch(test(3L), error = conditionMessage))),
                    "inside callback"),
          identical(wait(background(10L + 1L)), 11L))

# Unwind the native callback on the host, then resume unwinding on its
# caller's stack. Each cleanup must run exactly once in the right order.
recover <- function(restart) {
    e <- new.env()
    e$log <- character()
    log <- function(x) e$log <- c(e$log, x)
    inner <- function() {
        on.exit(log("inner"))
        gc()
        if (restart) invokeRestart("recover", 42L)
        stop("from R")
    }
    outer <- function() {
        on.exit(log("outer"))
        native_callback(inner)
    }
    result <- tryCatch(withRestarts(outer(), recover = identity),
                       error = conditionMessage)
    list(result, e$log)
}
for (fn in list(recover, compiler::cmpfun(recover))) {
    stopifnot(identical(wait(background(fn, FALSE)), list("from R", c("inner", "outer"))),
              identical(wait(background(fn, TRUE)), list(42L, c("inner", "outer"))))
}

# An unsupported operation can escape past a promise that was first
# forced inside a native callback. The session must be able to retry it.
attempt <- new.env()
attempt$first <- TRUE
delayedAssign("delayed", {
    if (attempt$first) {
        attempt$first <- FALSE
        thread_poll()
    }
    42L
})
err <- tryCatch(wait(background(native_callback(function() delayed))),
                error = identity)
stopifnot(inherits(err, "thread_error"), grepl("threadPoll", conditionMessage(err)),
          !attempt$first, identical(suppressWarnings(delayed), 42L))

# Exercise all the ordinary ways a stock DLL can be called. PACKAGE is
# metadata for dispatch, including when the routine is already resolved.
raw_address <- getNativeSymbolInfo("native_callback", "threadpolicy")$address
reg <- getDLLRegisteredRoutines("threadpolicy")
on_host <- function() {
    list(.C(reg$.C$native_cthread, 0L)[[1L]], .Fortran(reg$.Fortran$native_fthread, 0L)[[1L]],
         .External(reg$.External$native_external_thread),
         .External("native_external_thread", PACKAGE = "threadpolicy"))
}
stopifnot(identical(wait(background(on_host())), list(1L, 1L, TRUE, TRUE)))

# A first call that needs the host can transfer ownership and run the
# routine in one request. Warm up the wrapper before counting requests.
host <- reg$.External$native_external_thread
check_host <- compiler::cmpfun(function(i) .External(host))
expected <- rep(list(TRUE), 24L)
stopifnot(identical(mtlapply(1:24, check_host), expected))
before <- thread_info()$session_requests
stopifnot(identical(mtlapply(1:24, check_host), expected),
          thread_info()$session_requests - before == 24)

# Each of the first calls hands control to the host. A replacement
# runner must keep writing to the correct positions in the same list.
mixed <- function(i) {
    if (i <= 20L) .External(reg$.External$native_nargs, i)
    i
}
items <- setNames(1:1024, paste0("item", 1:1024))
stopifnot(identical(mtlapply(items, mixed), as.list(items)))

interfaces <- function(i) {
    list(.Call("native_callback", function() i, PACKAGE = "threadpolicy"),
         .Call(raw_address, function() i * 2L),
         .Call(reg$.Call$native_callback, function() i + 1L, PACKAGE = "threadpolicy"),
         .Call(reg$.Call$native_unspecified, function() i - 1L),
         .External("native_nargs", i, 2L, PACKAGE = "threadpolicy"),
         .External(reg$.External$native_nargs, i, PACKAGE = "threadpolicy"),
         .C("native_increment", x = i, PACKAGE = "threadpolicy"),
         .Fortran(reg$.Fortran$native_inc, x = i))
}
for (fn in list(interfaces, compiler::cmpfun(interfaces))) {
    expected <- fn(10L)
    job <- background(fn, 10L)
    stopifnot(identical(wait(job), expected),
              thread_info(job)[["native_calls"]] == 8L)
    stopifnot(identical(mtlapply(1:4, fn), lapply(1:4, fn)))
}
# A completed future remains usable in a native callback. A worker with
# exclusive access cannot wait for an interpreter it has parked.
ready <- background(13L)
stopifnot(identical(wait(ready), 13L))
read <- function() native_callback(function() {
    list(resolved(ready), thread_status(ready), wait(ready), wait_any(list(ready)))
})
stopifnot(identical(wait(background(read())), read()))

# A supplied map argument runs on the caller even when first requested
# after promotion or inside a host callback. Make the probe eligible
# for worker execution so it identifies the actual caller's OS thread.
old <- options(threads.native = list(reg$.External$native_external_thread))
where <- function() .External(reg$.External$native_external_thread)
stopifnot(identical(wait(background(where())), FALSE))
promoted <- function(i, y) { invisible(parse(text = "1L")); y }
host_request <- function(i, y) native_callback(function() y)
for (fn in list(function(i, y) y, promoted, host_request)) {
    set.seed(47L)
    invisible(runif(6L))
    expected <- list(TRUE, 13L, runif(1L))
    after <- runif(2L)
    set.seed(47L)
    answer <- mtlapply(1:2, fn, y = {
        thread_poll()
        invisible(gc())
        list(where(), wait(ready), runif(1L))
    })
    stopifnot(identical(answer, rep(list(expected), 2L)),
              identical(runif(2L), after))
}
options(old)

busy <- background(repeat {})
while (thread_status(busy) == "queued") {}
for (fn in list(promoted, host_request)) {
    err <- tryCatch(mtlapply(1L, fn, y = wait(busy)), error = identity)
    stopifnot(inherits(err, "thread_error"), grepl("unresolved", conditionMessage(err)))
}
for (read in list(function() wait(busy), function() wait_any(list(busy)))) {
    err <- tryCatch(wait(background(native_callback(read))), error = identity)
    stopifnot(inherits(err, "thread_error"), grepl("unresolved", conditionMessage(err)))
}
stopifnot(cancel(busy))
cat("Stock native interfaces, calling thread, nested GC and errors passed\n")
