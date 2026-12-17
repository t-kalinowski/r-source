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

## Proposed extensions

These are design notes for future work. The examples above use the
current API.

### One shared binding at a time

A worker could submit a write through the same [session request queue](../src/main/threads.c)
used for [dynamic lookups](../src/main/live.c). Start with the behavior
of `assign("x", "foo", envir = .GlobalEnv, inherits = FALSE)`.

1. Evaluate the right-hand side on the worker. Begin with plain scalar
   values the session can copy into its own heap. Keep the worker parked
   until the request completes. A binding pointing into a worker's
   private heap could outlive the object it points to.
2. At a safe point, the session checks the frame and binding and performs
   the assignment. Use the pool mutex to exchange requests and replies.
   Release it before executing R code. Reject active bindings, user
   databases and writes forbidden by ordinary binding or frame locks.
3. Acknowledge the write after publication. Invalidate cached lookups
   affected by the change, including lookups through child environments
   and cached functions. Retain earlier borrowed values while in use.
   Specify what concurrent readers can see before enabling this feature.

An acknowledged write would survive a later error or cancellation.
Replacement expressions such as `e$x <- value` also need tests for method
dispatch and rebinding of `e`. Keep arbitrary R callbacks out of the
session's lookup handler. A callback might itself wait for the worker.

### Job-local options and C accessors

A direct job can already use `options(warn = 2L)` without changing the
session's warning policy. Extend this model to ordinary package options.
Read a job's overrides first, then look up untouched names in the session.
Distinguish a locally removed option from one that was never set. Restore
old values with `options(old)` and discard the overrides when the job
exits, including on error and cancellation.

The R and C views must agree. A first extension would route
`Rf_GetOption1` through the worker dispatch table in
[the evaluator](../src/main/live.c) to the same [lookup](../src/main/options.c)
as `getOption()`. Packages could keep the stock C symbol. The current
worker contract does not cover this accessor. Check `options()`,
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

Joining path components is a separate operation. `file.path()` can use
the same worker-local string buffer as `paste()`. It was the first
failure for 11 of the [200 package operations](../tests/native-thread/compatibility/results.csv).
Supporting it would let those calls proceed to their next operation.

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
