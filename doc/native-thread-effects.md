# Native calls and shared state

Workers share one heap. Each thread in the pool has its own allocation
area and each job has its own evaluation state. The session owns shared
bindings. R's copy-on-modify rules let a worker keep using an ordinary
vector after the session changes its binding. Environments have reference
semantics. A native routine can also bypass copy-on-modify by writing
through a pointer.

## Reading a shared binding

Workers can read the same environment concurrently, even while the
session evaluates R. Ordinary reads need no lock per lookup. Each job
keeps the objects it has used alive.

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

When a worker first borrows a value, it atomically raises its reference
count to the maximum. For an ordinary vector this means either
interpreter will copy before modifying it. The count stays at the
maximum even after the worker returns. Environments keep their identity.
Garbage collection still determines when to reclaim each object.

Reading one element from a shared list makes that element shared too.
It leaves unread siblings alone. When returning a newly created list,
the worker has already counted its private references and marked the
borrowed ones. The session can take ownership of the list without
rechecking each element.

The session closes reads before it changes a shared binding or relinks
a hash table. It waits for readers to finish. While the session runs R,
a worker releases permission as soon as it has the binding's value.
The next read can get permission directly if the tables are open.
While the session waits, a worker can keep permission across reads.
The session can publish a read-only job's result without closing reads.
Workers can intern strings in the
shared table. A new symbol or lazy package load can still require the
session. Looking up an active binding's function is a metadata read.
Invoking the getter implicitly during a concurrent lookup remains
unsupported.

To tell the two kinds of work apart, compare `thread_info()` before and
after a map. The increase in `requests` counts operations involving
session data, including direct reads. The increase in `session_requests`
counts just the operations sent to the session. On first use, loading a
function from a package database or installing a new symbol can require
the session even if all the user's code does is read.

## Which collections pause other interpreters?

When the local area fills, the worker traces its own stacks and private
objects. It stops at shared objects. It can reuse the slots left by
temporary lists while the other workers keep computing. This works
because no other interpreter can use a private object concurrently.

For example, suppose a worker returns a closure over a local variable.
It traces the closure, its frame and everything reachable from that
frame until it meets shared objects. It detaches the surviving slots
from its allocation lists and queues them with the result. The worker
can start another job on the same pages immediately. The session links
the queued slots into its generations before exposing the closure or
tracing it in a joint collection. An assignment to a shared binding
publishes the reachable objects before updating the binding.

Suppose a worker reads `x`, then the caller removes `x` while the worker
is still using the value. The reference count tells R to copy before
modifying the value. It cannot tell the collector when the last reader
is done. The session records the handoff separately.

- A **young collection** can use these records to keep the values alive
  and promote them. It closes shared tables to readers while it runs.
  Workers doing local computation can continue.
- A **joint collection** pauses workers and traces their live stacks.
  This lets the session reclaim older objects that workers no longer
  hold. A full `gc()` takes this path when jobs are active. So can
  the next young collection after native code has had exclusive access.
  A native write could have removed the only recorded path to a value
  a worker still holds. A full collection also returns dead slots to
  idle workers and moves excess pages to the session's allocator.

Compare `thread_info()` before and after the work. The changes in
`young_collections` and `joint_collections` count session passes with
jobs outstanding. The changes in `worker_collections` and `worker_pages`
count local collections and newly allocated small-object pages across
completed jobs. After `wait(job)`, `thread_info(job)[["collections"]]`
counts that job's local collections, excluding its final result scan.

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
Ordinary frame and binding locks still apply. Concurrent writes
through an active binding or a user database are unsupported. Direct
access to the session's `.Random.seed` selects the session generator for
subsequent draws in that invocation. See [random streams](native-thread-rng.md).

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

### Default execution

The main interpreter and workers use one copy of the evaluator and
public C functions in `libR`. The calling thread selects the active
protection stack, allocation area, handlers, random generator and
interpreter state. Reading an exported data symbol directly can still
reach session storage.

An unreviewed routine may retain pointers, mutate state in another
library or depend on the thread that initialized it. With the default
policy, R pauses peers and runs that routine on the session thread.
R lends it the job's evaluation state and local allocation area.
Objects retained with `R_PreserveObject` become shared before the call
returns, including objects held only in the DLL's static storage.
A nonlocal exit stops at the C stack boundary and continues on the
originating thread.
A collection traces both suspended and active stacks.

After an ordinary native call returns, the workers resume together.
If the routine reaches an operation that needs the session allocator, R
transfers reachable allocations without moving objects. That job then
keeps exclusive access through its current invocation. A map yields at
that input boundary so other workers can take later inputs.

After waiting, `thread_info(job)[["host_calls"]]` counts handoffs to the
session thread. `promoted` is one if the job switched to the session allocator.
`exclusive` is one for either kind of pause. The corresponding pool
counters are `host_calls`, `promoted_jobs` and `exclusive_jobs`.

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

For a reviewed registration in an existing binary, the caller can
[select just that routine](native-threads.md#existing-package-binaries).
The broader `"concurrent"` setting can expose data races in package
code. R cannot intercept a write to a static buffer or through a raw
pointer. Never retry a failed expression automatically. It may already
have produced side effects.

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
reads nor changes the working directory. A worker calling `setwd()`
changes the process directory under exclusive access. That change
remains visible after the call. Use absolute paths when other jobs
might also change directories.
