# Native calls and shared state

Direct workers can evaluate R in parallel because the session owns shared
bindings and each job owns its evaluation state and allocations. R's
copy-on-modify rules let a worker keep using an ordinary vector after the
session changes its binding. Environments have reference semantics. A
native routine can also bypass copy-on-modify by writing through a pointer.

## What works today

### Let the session publish a result

If a job produces a new value for a binding, do the assignment in the
session. If `wait()` signals an error, the assignment never runs.

```r
job <- background({
    e <- new.env(parent = emptyenv())
    e$x <- "foo"
    e$x
})
.GlobalEnv$x <- wait(job)
```

For independent results, use `wait_any()` to update an environment as
each job finishes. `then()` schedules more work on a worker.

```r
results <- new.env(parent = emptyenv())
jobs <- list(a = background(sum, 1:10), b = background(sum, 1:20))
while (length(jobs)) {
    i <- wait_any(jobs)
    results[[names(jobs)[i]]] <- wait(jobs[[i]])
    jobs[[i]] <- NULL
}
```

For a shared counter, return the increments and add them in the session.
Serializing two assignments alone still lets both workers read the same
old value and overwrite each other's updates.

### Opt in a native routine

Start with the [package examples](../tests/native-thread/integration/packages/README.md).
The fork checks the registered symbol, calling convention, address and
arity and keeps the initialized DLL loaded. The author is responsible
for checking all code the routine can reach, including callbacks and any
mutable static storage in its dependencies.

Use the [supported C API](native-threads.md#package-author-opt-in).
Read borrowed inputs with accessors such as `REAL_RO` or `INTEGER_ELT`.
Allocate private outputs and scratch space. Finish using borrowed data
pointers before an interrupt check or callback. A worker has its own
protection stack and error handlers. A pthread started by a package
has neither.

Serializing native calls alone would still let one of them modify a
vector that another worker is reading in ordinary R code. Run calls
that need the session in the caller. Avoid retrying failed worker code
there, since it may already have produced side effects.

## Experiments and proposed extensions

The `native-thread-effects` branch tests three changes separately from
the release builds. General shared writes, arbitrary changes to session
options and worker `setwd()` remain outside the experiment.

### One shared binding at a time

In a disposable session built from this branch, try

```r
x <- "before"
job <- background({
    old <- x
    .GlobalEnv$x <- "foo"
    c(old, x)
})
stopifnot(identical(wait(job), c("before", "foo")), identical(x, "foo"))
```

The worker can use `$<-` or `assign(..., envir = .GlobalEnv, inherits = FALSE)`
to publish one ordinary character scalar with no attributes. It passes
the interned string through the [session request queue](../src/main/threads.c)
and waits. At a safe point the session constructs a fresh vector, checks
the [binding](../src/main/envir.c) and performs the assignment. The pool
mutex protects the handoff and is released before the assignment. A
binding never points into a worker's private heap.

The session then increments a counter. At the next shared lookup each
worker checks the counter and discards stale value and function entries.
Previously borrowed objects stay valid. This rule applies to writes
through the experimental path. Ordinary session writes retain their
existing cache behavior.

The [test](../tests/native-thread/live-global.R) observes a write before
the job finishes. An error or cancellation after publication leaves the
change in place. Competing writers have no guaranteed order. Keep
read-modify-write operations in the caller. The experiment excludes other
frames, locked and active bindings, promises, `.Random.seed` and general
R objects. It leaves `[[<-` and `<<-` unchanged.

### Job-local options and C accessors

A direct job can already use `options(warn = 2L)` without changing the
session's warning policy. Extend this model to ordinary package options.
Read a job's overrides first, then look up untouched names in the session.
Distinguish a locally removed option from one that was never set. Restore
old values with `options(old)` and discard the overrides when the job
exits, including on error and cancellation.

On the experimental branch, `Rf_GetOption1` uses the worker dispatch
table in [the evaluator](../src/main/live.c) to reach the same
[lookup](../src/main/options.c) as `getOption()`. The stock C symbol
stays available. Check `options()`,
`.Options` and any cached interpreter flags before supporting more
settings. Leave process and pool settings under session control.

This approach also works for extending the C API incrementally. Keep
the usual entry point, route calls on a direct worker to that interpreter
and test both paths with one stock-built DLL. A small header could define
the opt-in table from the same entries used for ordinary registration.
It should require no new linker dependency on the fork.

### Working directories

A mutex around [the call to `chdir()`](../src/main/util.c) only orders
the directory changes. A second thread can change the directory between
the first thread's `setwd()` and its next relative file open. Today,
construct absolute paths in the session and keep file I/O there.

Joining path components is a separate operation. On this branch
`file.path()` uses the same worker-local string buffer as `paste()`.
It was the first failure for 11 of the [200 package operations](../tests/native-thread/compatibility/results.csv)
on the release build. Those operations may have further dependencies.

On Linux, [`unshare(CLONE_FS)`](https://man7.org/linux/man-pages/man2/unshare.2.html)
can separate one thread's working directory, root directory and umask.
A pooled worker would need to start each job with the intended directory
and reset its state even after cancellation. A directory descriptor
and [`fchdir()`](https://man7.org/linux/man-pages/man2/chdir.2.html)
can preserve directory identity across a rename. Native code running on
other threads may still see a different directory. The
[default Docker profile](https://docs.docker.com/engine/security/seccomp/)
can deny `unshare`. If isolation is unavailable, continue to reject
worker `setwd()`.
