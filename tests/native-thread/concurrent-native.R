options(threads = 2L, warn = 2, threads.native = "concurrent")
library(threadpolicy)
reg <- getDLLRegisteredRoutines("threadpolicy")
compute <- reg$.Call$native_compute
count <- reg$.External$native_nargs

# The public parser keeps process-wide state. A worker entering it from
# a concurrent DLL must use the same coordination as parse() does.
parse_text <- function(i) {
    text <- if (i %% 2L) paste0("x <- ", i, "L\nx * 2L") else "x <- )"
    tryCatch(.Call(reg$.Call$native_parse, text), error = conditionMessage)
}
job <- background(parse_text, 1L)
stopifnot(identical(wait(job), expression(x <- 1L, x * 2L)),
          thread_info(job)[["exclusive"]] == 1,
          identical(mtlapply(1:12, parse_text), lapply(1:12, parse_text)))

# This package has only the standard R registration tables. Check admission
# before the rendezvous so a serialized implementation fails immediately.
job <- background(native_callback(function() .External(count, 1L, 2L)))
stopifnot(identical(wait(job), 2L), thread_info(job)[["exclusive"]] == 0,
          thread_info(job)[["native_calls"]] == 2)

# Each invocation enters C with a live protection stack and waits for the
# other invocation inside its callback. Both must be running for either to
# return. No scheduling order or elapsed time is assumed.
gate <- new.env(parent = emptyenv())
compute_pair <- function(i) {
    .Call(compute, environment(), function() {
        gate[[as.character(i)]] <- TRUE
        while (is.null(gate[[as.character(3L - i)]])) {}
        gc()
        i + 10L
    }, i)
}
for (fn in list(compute_pair, compiler::cmpfun(compute_pair))) {
    gate <- new.env(parent = emptyenv())
    before <- thread_info()$exclusive_jobs
    stopifnot(identical(mtlapply(1:2, fn), list(c(1L, 11L), c(2L, 12L))),
              thread_info()$exclusive_jobs == before)
}

# A condition must unwind only the interpreter that raised it.
checked <- function(i) {
    .Call(compute, environment(), function() {
        if (i %% 2L) stop("odd")
        i * 2L
    }, i)
}
recover <- function(i) tryCatch(checked(i), error = conditionMessage)
expected <- function(i) if (i %% 2L) "odd" else c(i, i * 2L)
stopifnot(identical(mtlapply(1:40, recover), lapply(1:40, expected)))

# Objects preserved across a collection or linked into the finalizer list
# must still be valid when the worker returns.
roundtrip <- reg$.Call$native_roundtrip
preserve <- function(i) {
    .Call(roundtrip, environment(), function(x) x * 2L, i)
}
job <- background(preserve, 4L)
stopifnot(identical(wait(job), list(FALSE, 8L)), thread_info(job)[["exclusive"]] == 0)

# Paired preserves can span shared assignments without excluding
# another invocation. Both workers must reach the gate before either leaves.
keep <- reg$.Call$native_keep
take <- reg$.Call$native_take
hold <- function(i) {
    a <- .Call(keep, rep.int(i, 8192L))
    b <- .Call(keep, rep.int(-i, 8192L))
    gate[[as.character(i)]] <- TRUE
    while (is.null(gate[[as.character(3L - i)]])) {}
    gc()
    sum(.Call(take, a), .Call(take, b))
}
gate <- new.env(parent = emptyenv())
before <- thread_info()$exclusive_jobs
stopifnot(identical(mtlapply(1:2, hold), list(0L, 0L)), thread_info()$exclusive_jobs == before)

# A registration that outlives the call transfers to the session.
for (mode in c("return", "promote", "error")) {
    job <- background({
        token <- .Call(keep, rep.int(42L, 8192L))
        if (mode == "promote") .Call(reg$.Call$native_with_finalizer, new.env())
        if (mode == "error") {
            gate$token <- token
            stop("preserved")
        }
        token
    })
    if (mode == "error") {
        stopifnot(inherits(tryCatch(wait(job), error = identity), "error"))
        token <- gate$token
    } else token <- wait(job)
    invisible(gc())
    stopifnot(identical(.Call(take, token), rep.int(42L, 8192L)))
}

# A preserved object can reach the session through an opaque C address.
# Release one before the worker exits and another after cancellation.
gate$tokens <- NULL
job <- background({
    gate$tokens <- list(.Call(keep, rep(1, 8192L)), .Call(keep, rep(2, 8192L)))
    repeat {}
})
while (is.null(gate$tokens) && !resolved(job)) thread_poll()
invisible(gc())
stopifnot(identical(.Call(take, gate$tokens[[1L]]), rep(1, 8192L)), cancel(job),
          inherits(tryCatch(wait(job), error = identity), "thread_cancelled"))
invisible(gc())
stopifnot(identical(.Call(take, gate$tokens[[2L]]), rep(2, 8192L)))

# A shared input is already on the session heap. Releasing it must
# remove the registration, so it can be collected after its last use.
keeper <- new.env(parent = emptyenv())
gone <- FALSE
invisible(reg.finalizer(keeper, function(x) gone <<- TRUE))
job <- background(.Call(keep, keeper))
token <- wait(job)
stopifnot(thread_info(job)[["exclusive"]] == 0)
rm(job, keeper)
invisible(gc())
stopifnot(!gone, is.environment(.Call(take, token)))
invisible(gc())
stopifnot(gone)

finalize <- reg$.Call$native_with_finalizer
released <- new.env()
token <- wait(background(.Call(finalize, released)))
invisible(gc())
stopifnot(!isTRUE(released$done))
rm(token)
invisible(gc())
stopifnot(isTRUE(released$done))

store <- reg$.Call$native_store
stored <- reg$.Call$native_stored
token <- wait(background(.Call(store, NULL)))
invisible(gc())
stopifnot(is.null(wait(background(.Call(store, token)))))
invisible(gc())
stopifnot(identical(.Call(stored, token), 43L))

# A package can keep a mutable call in an external pointer and fill in a
# fresh, unprotected argument using SETCADR.
update <- reg$.Call$native_set_call
expr <- call("identity", NULL)
token <- .Call(reg$.Call$native_hold, expr)
invisible(wait(background(.Call(update, token, list(1:10, 42L)))))
invisible(gc())
stopifnot(identical(eval(expr), list(1:10, 42L)))

# Inspecting a binding must not force it, execute an active getter or
# promote the worker. Compare all binding kinds against the caller.
kind <- reg$.Call$native_binding_type
inspect <- function(env) {
    list(.Call(kind, quote(absent), env), .Call(kind, quote(x), env),
         .Call(kind, quote(get), env), .Call(kind, quote(later), env),
         .Call(kind, quote(list), baseenv()), .Call(kind, quote(x), emptyenv()))
}
for (hash in c(TRUE, FALSE)) {
    env <- new.env(hash = hash)
    env$x <- 1L
    makeActiveBinding("get", function() stop("unexpected read"), env)
    delayedAssign("later", 42L, assign.env = env)
    before <- inspect(env)
    job <- background(inspect, env)
    stopifnot(identical(wait(job), before), thread_info(job)[["exclusive"]] == 0,
              identical(inspect(env), before), identical(env$later, 42L))
    after <- inspect(env)
    stopifnot(!identical(after, before))
    invisible(mtlapply(list(env, env), inspect))
    requests <- thread_info()$session_requests
    stopifnot(identical(mtlapply(list(env, env), inspect), list(after, after)),
              thread_info()$session_requests == requests)
}

# Metadata is a read. It must not execute the getter or force the promise,
# and a later call must see a replacement in the same environment.
field <- reg$.Call$native_binding_field
metadata <- function(env) {
    list(.Call(field, quote(later), env, 1L), .Call(field, quote(later), env, 2L),
         .Call(field, quote(now), env, 3L), .Call(field, quote(get), env, 4L),
         activeBindingFunction("get", env))
}
for (hash in c(TRUE, FALSE)) {
    scope <- new.env()
    frame <- new.env(hash = hash, parent = emptyenv())
    delayedAssign("later", stop("forced"), scope, frame)
    delayedAssign("now", 21L * 2L, scope, frame)
    stopifnot(identical(frame$now, 42L))
    makeActiveBinding("get", function() stop("getter"), frame)
    for (fn in list(metadata, compiler::cmpfun(metadata))) {
        expected <- fn(frame)
        job <- background(fn, frame)
        stopifnot(identical(wait(job), expected), thread_info(job)[["exclusive"]] == 0)
        before <- thread_info()$session_requests
        stopifnot(identical(mtlapply(list(frame, frame), fn), list(expected, expected)),
                  thread_info()$session_requests == before)
        delayedAssign("later", stop("replacement"), frame, frame)
    }
}

# Admit selected registrations from an unmodified DLL. A fresh query
# returns different R handles for the same routines.
selected <- getDLLRegisteredRoutines("threadpolicy")
options(threads.native = list(selected$.Call$native_compute,
                              selected$.Call$native_callback,
                              selected$.External$native_nargs))
job <- background(native_callback(function() .External(count, 1L)))
stopifnot(identical(wait(job), 1L), thread_info(job)[["exclusive"]] == 0)
named <- function(i) {
    list(.Call("native_callback", function() i, PACKAGE = "threadpolicy"),
         .External("native_nargs", i, PACKAGE = "threadpolicy"),
         .Call(reg$.Call$native_callback, function() i + 1L, PACKAGE = "threadpolicy"),
         .External(count, i, i, PACKAGE = "threadpolicy"),
         .Call("native_callback", function() i + 2L))
}
for (fn in list(named, compiler::cmpfun(named))) {
    job <- background(fn, 10L)
    stopifnot(identical(wait(job), named(10L)), thread_info(job)[["native_calls"]] == 5,
              thread_info(job)[["exclusive"]] == 0)
    before <- thread_info()$exclusive_jobs
    stopifnot(identical(mtlapply(1:16, fn), lapply(1:16, named)),
              thread_info()$exclusive_jobs == before)
}
gate <- new.env(parent = emptyenv())
stopifnot(identical(mtlapply(1:2, compute_pair), list(c(1L, 11L), c(2L, 12L))))

# A second registration of the very same C function is a different
# contract. Changing its display name must not grant permission.
other <- reg$.Call$native_unspecified
other$name <- "native_callback"
job <- background(.Call(other, function() 42L))
stopifnot(identical(wait(job), 42L), thread_info(job)[["exclusive"]] == 1)
job <- background(.Call("native_unspecified", function() 42L, PACKAGE = "threadpolicy"))
stopifnot(identical(wait(job), 42L), thread_info(job)[["exclusive"]] == 1)
raw <- getNativeSymbolInfo("native_callback", "threadpolicy")$address
job <- background(.Call(raw, function() 42L))
stopifnot(identical(wait(job), 42L), thread_info(job)[["exclusive"]] == 1)
host <- reg$.External$native_external_thread
stopifnot(isTRUE(wait(background(.External(host)))))

# Keep the submitted policy alive independently of the current option.
gate <- new.env()
options(threads.native = list(selected$.External$native_external_thread))
job <- background({
    while (is.null(gate$go)) {}
    .External(host)
})
options(threads.native = "auto")
rm(selected)
invisible(gc())
gate$go <- TRUE
stopifnot(identical(wait(job), FALSE), thread_info(job)[["exclusive"]] == 0,
          isTRUE(wait(background(.External(host)))))

for (invalid in list("invalid", list("native_callback"), list(reg$.C$native_increment))) {
    options(threads.native = invalid)
    problem <- tryCatch(background(1L), error = identity)
    stopifnot(inherits(problem, "error"), grepl("threads.native", conditionMessage(problem)))
}
cat("Simultaneous stock DLL calls, allocation, GC and callback errors passed\n")
