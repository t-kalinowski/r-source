options(threads.direct = TRUE, threads = 3L, warn = 2)
library(nativecompat)
calls <- getDLLRegisteredRoutines("nativecompat")$.Call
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

# Only the registered record determines which code can run. An isolated
# interpreter opt-in does not authorize calls in the session's DLL.
other <- calls$native_pointer
fake <- entry
fake$address <- other$address
for (job in list(background(.Call(entry)), background(.Call(entry, 1L, 2L)),
                 background(.Call("native_identity", 1L)),
                 background(.Call(other)), background(.Call(fake, 1L)))) {
    err <- tryCatch(wait(job), error = identity)
    stopifnot(inherits(err, "thread_error"), grepl(".Call", conditionMessage(err), fixed = TRUE),
              thread_info(job)[["native_calls"]] == 0)
}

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
stale <- tryCatch(wait(background(invoke, e)), error = identity)
stopifnot(inherits(stale, "thread_error"))
cat("Registered direct native calls, identity, arity, cancellation and DLL lifetime passed\n")
