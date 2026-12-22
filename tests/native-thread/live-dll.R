options(threads = 3L, warn = 2)
library(nativecompat)
calls <- getDLLRegisteredRoutines("nativecompat")$.Call

# The stock-built DLL uses the same binding entry points in both
# interpreters. A native lookup must respect the worker's RNG boundary.
read_binding <- calls$native_read
bind <- calls$native_bind
remove_binding <- calls$native_remove
set.seed(42L)
seed <- background(.Call(read_binding, globalenv(), quote(.Random.seed), NULL))
problem <- tryCatch(wait(seed), error = identity)
stopifnot(inherits(problem, "thread_error"),
          grepl(".Random.seed", conditionMessage(problem), fixed = TRUE))

bindings <- function(parent, ref) {
    key <- quote(answer)
    child <- new.env(parent = parent)
    first <- .Call(bind, parent, key, list(ref, 1:3), FALSE)
    second <- .Call(bind, child, key, list(ref, 4:6), TRUE)
    stopifnot(identical(second, .Call(read_binding, child, key, NULL)),
              !.Call(remove_binding, child, key),
              .Call(remove_binding, parent, key))
    list(first, second, .Call(read_binding, child, key, "absent"))
}
ref <- new.env()
expected <- bindings(new.env(parent = emptyenv()), ref)
for (fn in list(bindings, compiler::cmpfun(bindings))) {
    parent <- new.env(parent = emptyenv())
    job <- background(fn, parent, ref)
    stopifnot(identical(wait(job), expected), !exists("answer", parent),
              thread_info(job)[["native_calls"]] == 6L)
}
makeActiveBinding("hook", function(...) stop("active setter ran"), parent)
problem <- tryCatch(wait(background(.Call(bind, parent, quote(hook), 1L, FALSE))),
                    error = identity)
stopifnot(inherits(problem, "thread_error"),
          grepl("cannot write active binding", conditionMessage(problem), fixed = TRUE))

entry <- calls$native_identity
path <- getLoadedDLLs()[["nativecompat"]][["path"]]
invoke <- function(x) .Call(entry, x)
e <- new.env()
compiled <- compiler::cmpfun(invoke)
for (f in list(invoke, compiled)) {
    job <- background(f, e)
    stopifnot(identical(wait(job), e), thread_info(job)[["native_calls"]] == 1,
              identical(mtlapply(list(e, e, e), f), list(e, e, e)))
}
stopifnot(thread_info(job)[["bytecode"]] > 0)

# Errors and warnings from a stock DLL use worker handlers. An explicit
# call in the native API must survive the trip through the handler.
signal <- calls$native_condition
source_call <- quote(compute(x))
handler <- function(i)
    tryCatch(.Call(signal, source_call, i), warning = identity, error = identity)
for (i in 1:4) {
    cond <- wait(background(handler, i))
    stopifnot(inherits(cond, if (i == 4L) "simpleError" else "simpleWarning"),
              identical(conditionMessage(cond), paste0("numeric argument ", i,
                                                       if (i == 2L) "\n" else "")))
    if (i > 1L) stopifnot(identical(conditionCall(cond), source_call))
}
stopifnot(identical(wait(background(suppressWarnings(.Call(signal, source_call, 2L)))),
                    source_call))

# Console writes use the host's connections, including both sink stacks.
output <- capture.output(invisible(wait(background(handler, 5L))))
diagnostic <- capture.output(invisible(wait(background(handler, 6L))), type = "message")
stopifnot(identical(output, "native output"), identical(diagnostic, "native diagnostic"))

# The actual registration determines arity, including for a renamed entry.
other <- calls$native_pointer
fake <- entry
fake$address <- other$address
for (job in list(background(.Call(entry)), background(.Call(entry, 1L, 2L)),
                 background(.Call(fake, 1L)))) {
    err <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(err, "thread_error"), grepl(".Call", conditionMessage(err), fixed = TRUE),
              thread_info(job)[["native_calls"]] == 0)
}
ordinary <- background(.Call(other))
stopifnot(typeof(wait(ordinary)) == "externalptr",
          thread_info(ordinary)[["exclusive"]] == 1)
# R_forceSymbols() must also apply to the ordinary name resolver.
by_name <- function() .Call("native_identity", 1L)
job <- background(by_name())
err <- tryCatch(wait(job), error = identity)
stopifnot(inherits(err, "thread_error"), thread_info(job)[["native_calls"]] == 0,
          identical(conditionMessage(err), tryCatch(by_name(), error = conditionMessage)))

# R registers both .External conventions in one table. The opt-in must
# distinguish their signatures, including a variadic registration.
external <- getDLLRegisteredRoutines("nativecompat")$.External
count <- external$native_nargs
frame <- external$native_frame
inspect <- function(x) {
    list(.External(count), .External(count, x, 1:3, a = "foo"),
         identical(.External2(frame), environment()))
}
for (fn in list(inspect, compiler::cmpfun(inspect))) {
    job <- background(fn, e)
    stopifnot(identical(wait(job), list(0L, 3L, TRUE)),
              thread_info(job)[["native_calls"]] == 3)
}
# Check both external conventions and .Call on the direct map path.
check <- function(i) list(.Call(entry, i), .External(count, i),
                          identical(.External2(frame), environment()))
expected <- lapply(1:37, check)
stopifnot(identical(mtlapply(1:37, check), expected))
before <- thread_info()$session_requests
again <- mtlapply(1:37, check)
stopifnot(identical(again, expected), thread_info()$session_requests == before)

for (job in list(background(.External(frame)), background(.External2(count)),
                 background(.External2(frame, 1L)), background(.External(entry)),
                 background(.Call(count)), background(.External(external$native_unlisted)))) {
    err <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(err, "thread_error"), thread_info(job)[["native_calls"]] == 0)
}

# Use the original initialized DLL with an ordinary stock C API.
language <- calls$native_language
expr <- quote(list(a, b, c, d))
# Public pairlist setters acquire the session before touching shared
# cells. The eighth case traverses a private head into a shared tail.
for (i in 1:8) {
    job <- background(.Call(language, expr, i))
    stopifnot(identical(wait(job), .Call(language, expr, i)),
              thread_info(job)[["exclusive"]] == 1)
}
construct <- function(x) {
    gctorture(TRUE)
    .Call(language, x, 0L)
}
job <- background(construct, expr)
out <- wait(job)
invisible(gc())
stopifnot(identical(out, .Call(language, expr, 0L)),
          identical(expr, quote(list(a, b, c, d))),
          thread_info(job)[["exclusive"]] == 0,
          thread_info(job)[["adopted_bytes"]] > 0)

invisible(native_worker)
invisible(native_error)
invisible(native_make)
x <- rep(2.5, 32768L)
for (fun in list(native_worker, compiler::cmpfun(native_worker))) {
    jobs <- lapply(1:12, function(i) background(fun, x))
    invisible(gc())
    for (job in jobs)
        stopifnot(identical(wait(job), list(TRUE, sum(x))),
                  thread_info(job)[["native_calls"]] == 1,
                  thread_info(job)[["peak_heap_bytes"]] < 8 * length(x))
}

# The original DLL's protection and allocation calls must use the worker
# stack and collector, including the write barrier on each list element.
n <- 36000L
jobs <- lapply(1:3, function(i) background(native_make, n))
invisible(gc())
for (job in jobs) {
    out <- wait(job)
    stopifnot(thread_info(job)[["collections"]] > 0,
              thread_info(job)[["adopted_bytes"]] >= n * 32 * 8,
              identical(out[[1L]], as.double(0:31)),
              identical(out[[n]], as.double(n - 1L + 0:31)))
}
failure <- tryCatch(wait(background(native_error)), error = identity)
stopifnot(inherits(failure, "simpleError"), inherits(failure, "thread_error"),
          identical(conditionMessage(failure), "native expected condition"),
          identical(wait(background(tryCatch(native_error(), error = function(e) 42L))), 42L))

# Stock extensions often read through REAL() and INTEGER(). The argument
# is still read-only, even though the returned pointer is not const.
writable <- calls$native_writable
read_first <- function(x) .Call(writable, x)
stopifnot(identical(wait(background(read_first, x)), 2.5),
          identical(mtlapply(rep(list(x), 8L), read_first), rep(list(2.5), 8L)))

# Explicit writes to borrowed storage must still fail.
replace <- calls$native_replace
input <- list(e)
err <- tryCatch(wait(background(.Call(replace, input))), error = identity)
stopifnot(inherits(err, "thread_error"), grepl("shared", conditionMessage(err)))
stopifnot(identical(x, rep(2.5, 32768L)), identical(input, list(e)))
modify <- calls$native_modify
inputs <- function() list(42L, TRUE, c(a = 1L), c(b = 2L), 3.5, c("a", "b"),
                          1i, as.raw(1), c(1L, 2L), c(TRUE, FALSE), c(1, 2),
                          c(1i, 2i), as.raw(1:2))
xs <- inputs()
readers <- c(1L, 2L, 7L, 8L)
for (i in readers)
    stopifnot(identical(wait(background(.Call(modify, xs[[i]], i))),
                        .Call(modify, xs[[i]], i)))
for (i in setdiff(seq_along(xs), readers)) {
    err <- tryCatch(wait(background(.Call(modify, xs[[i]], i))), error = identity)
    stopifnot(inherits(err, "thread_error"), grepl("shared", conditionMessage(err)))
}
stopifnot(identical(xs, inputs()))
local_set <- function(x, i) .Call(modify, x[1:2], i)
for (i in c(6L, 9:13))
    stopifnot(identical(wait(background(local_set, xs[[i]], i)), xs[[i]][c(2L, 2L)]))
last <- calls$native_last
end <- function(x) .Call(last, x)
job <- background(end, 1:1000000)
stopifnot(identical(wait(job), 1000000L), thread_info(job)[["peak_heap_bytes"]] < 1e6,
          identical(wait(background(end, c(5L, 7L))), 7L))

# Cancellation at a public C API checkpoint and a joint GC inside native
# work must use the worker's interpreter state.
spin <- calls$native_spin
job <- background(.Call(spin))
while (!resolved(job) && !thread_info(job)[["native_calls"]]) thread_poll()
stopifnot(!resolved(job))
invisible(gc())
stopifnot(cancel(job), inherits(tryCatch(wait(job), error = identity), "thread_cancelled"))

# The main thread cannot unload code a worker has been authorized to
# enter. Publication releases the pin, including after cancellation.
hold <- function(x) { .Call(entry, x); repeat {} }
job <- background(hold, e)
while (!resolved(job) && !thread_info(job)[["native_calls"]]) thread_poll()
stopifnot(!resolved(job))
problem <- tryCatch(dyn.unload(path), error = identity)
stopifnot(inherits(problem, "error"), grepl("worker", conditionMessage(problem)),
          cancel(job), inherits(tryCatch(wait(job), error = identity), "thread_cancelled"),
          identical(wait(background(invoke, e)), e))
dyn.unload(path)
for (job in list(background(invoke, e), background(.External(count)),
                 background(.External2(frame)))) {
    stale <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(stale, "thread_error"), thread_info(job)[["native_calls"]] == 0)
}
cat("Direct native calls, private GC, errors, cancellation and DLL lifetime passed\n")
