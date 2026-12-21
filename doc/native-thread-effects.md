# Native calls and shared state

Workers can evaluate R in parallel because the session owns shared
bindings and each job owns its evaluation state and allocations. R's
copy-on-modify rules let a worker keep using an ordinary vector after the
session changes its binding. Environments have reference semantics. A
native routine can also bypass copy-on-modify by writing through a pointer.

## Reading a shared binding

Two workers can read the same environment at the same time. While the
session waits for a map, workers read ordinary bindings directly without
taking a lock per lookup. Each job keeps the objects it has used alive.

R searches the local and enclosing environments first. If it reaches
`.GlobalEnv`, the session and workers share one cache of binding
locations. Whoever finds a name first can record its location. Every
lookup reads the current value there. This works for a vector, a
function or any other ordinary binding. A call keeps looking if it
finds a non-function, so after `list <- 42`, `list` is 42 and
`list(1)` can still call the base function.

The location is one pointer, either a binding cell tagged with the
symbol or the symbol itself for base. A worker can store it atomically
without allocating on the session heap. A collision replaces one entry.
The next reader checks the name and searches again if it differs.
R clears affected entries when a name is masked or removed or the
search path changes.

For example, suppose a worker has evaluated `saved <- x`. A subsequent
assignment to `x` can change what the worker finds on its next lookup.
It still has the original object in `saved`. If the original object is
an environment, changes to its contents remain visible through `saved`.

The session needs a point where it can safely change the tables. Growing
a hash table can move bindings from one chain to another, even if the
worker is reading a different name. Before resuming R code the session
waits for readers to finish or reach a checkpoint and marks borrowed
objects as shared. A future can still queue a lookup while the session
is running other code. Shared active bindings are unsupported.

To tell the two kinds of work apart, compare `thread_info()` before and
after a map. The increase in `requests` counts operations involving
session data, including direct reads. The increase in `session_requests`
counts just the operations sent to the session. On first use, loading a
function from a package database or installing a new symbol can require
the session even if all the user's code does is read.

## Writing a shared binding

A worker can assign to a binding in an ordinary environment,
including `.GlobalEnv`. The right-hand side can be any R value the
worker can produce. For example, publish a list and a closure.

```r
out <- new.env(parent = emptyenv())
job <- background({
    x <- 1:4
    out$values <- list(x = x, total = sum(x))
    out$read <- function() x
    x <- x + 1L
    NULL
})
wait(job)
stopifnot(identical(out$values$x, 1:4), identical(out$read(), 2:5))
```

The worker evaluates each right-hand side. The session takes ownership
of reachable worker allocations in place, then updates one binding.
The closure keeps its actual enclosing environment. The list keeps the
vector that `x` referred to when the list was made.

Use `assign()` or `[[<-` for a computed name. A superassignment (`<<-`)
searches enclosing frames as usual. A later `rm()` removes the binding.
Ordinary frame and binding locks still apply. A worker cannot run shared
active bindings, change the session's `.Random.seed`, or write through a
user database.

Each lookup resolves the name again. A reader racing an assignment can
see either value. Two workers doing `out$n <- out$n + 1L` can both read
the same old value. For a counter, return increments and add them in the
session. For independent results, each worker can write its own name.

A write can become visible before the job finishes. Cancellation or an
error leaves completed writes in place. To update a binding only after
success, use `out$result <- wait(job)` in the session. For example,

```r
jobs <- list(a = background(sum, 1:10), b = background(sum, 1:20))
while (length(jobs)) {
    i <- wait_any(jobs)
    out[[names(jobs)[i]]] <- wait(jobs[[i]])
    jobs[[i]] <- NULL
}
```

## Session options

`getOption()`, `options()` and `Rf_GetOption1` read the session's
options. A worker can change them with `options()`. As with a
binding, the change can be visible before `wait()` and survives a later
error. Save and restore a setting in the caller when several jobs
should share it.

For example, to suppress warnings from a single expression, use
`suppressWarnings()` around that expression. Setting `warn = -1` would
affect every worker and the session.

## Calling native code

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

### Reading and writing bindings from C

An opted-in routine can call `R_getVar`, `R_getVarEx`,
`R_existsVarInFrame`, `Rf_defineVar`, `Rf_setVar` and
`R_removeVarFromFrame` with their usual signatures. The
[compiled example](../tests/native-thread/fixtures/nativecompat/src/compat.c)
and its [driver](../tests/native-thread/live-dll.R) exercise these calls
against the same shared environments as R code. Finish constructing a
value before publishing it. Other workers may read it as soon as the
binding has been assigned.

### Reading an option from C

`Rf_GetOption1` follows the same path as `getOption()`. Try the
[single-routine example](../tests/native-thread/integration/option/workeroption.c).
The DLL has one reviewed method, so it can use the same array for
ordinary registration and worker opt-in. From a clean directory with
the example and its [driver](../tests/native-thread/integration/option/option.R),
run

```sh
/path/to/stock/bin/R CMD SHLIB workeroption.c
/path/to/stock/bin/Rscript --vanilla option.R stock
/path/to/fork/bin/Rscript --vanilla option.R worker
```

### File paths

`file.path()` joins strings using the ordinary base primitive. It neither
reads nor changes the working directory. Keep calls to `setwd()` in
the session.
