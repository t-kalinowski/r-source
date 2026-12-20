# Native multithreading in R 4.6.2

The [project homepage](https://t-kalinowski.github.io/r-source/) has
Ubuntu packages, Docker images and examples. The [interactive
guide](https://t-kalinowski.github.io/r-source/guide.html) walks through
memory ownership, job dependencies, measurements and limits. You can
also [render the guide locally](native-threads-guide/README.md).

## Status

This branch starts at the unmodified **R 4.6.2 release** in `wch/r-source`,
commit `e85781e32cde2aa7021b921ee183972bd7988448`, SVN revision 90785.
It runs ordinary R expressions on pthreads in the same process. There
is no interpreter lock around ordinary evaluation. Direct workers read
the session's R objects and resolve lexical names when needed. They
allocate on private pages and hand surviving storage back to the session.
The [implementation plan](../PROJECT.md) tracks the transition from
isolated snapshots to this shared heap.

**The backend is experimental and requires Linux, glibc and a shared libR.**
Try it first in a separate installation. The calling thread can use its
existing package library. Worker package calls, class dispatch and dynamic
lookup are restricted. Unsupported operations can fail during submission
or when retrieving the result. The [validation report](native-thread-validation.md)
describes the tested configurations, performance and remaining limits.

The [200-package comparison](../tests/native-thread/compatibility/README.md)
used the same installed R 4.6 binaries on Ubuntu 24.04 x86-64. All 200
selected operations matched stock R before submitting work and after
waiting for it. During a job, loading `renv` and calling `lubridate::ymd()`
tried to change the process locale and failed. On both 0.1.2 and the
0.1.3 preview, 31 of the 200 operations ran successfully on a direct worker.

The serial interpreter retains the upstream evaluator, `SEXPREC` and
`RCNTXT` layouts and public C API. Each native activation records its
enclosing R context. Normal return or a jump past that context removes
the activation. A jump caught inside the callback keeps it active.

## Build

Use a Linux/glibc host with R's normal C/Fortran build dependencies. A shared
`libR` is required. From this checkout:

```sh
mkdir ../r-thread-build
cd ../r-thread-build
../r-source/configure --enable-R-shlib --with-x=no \
  --without-recommended-packages --with-readline=no --with-tcltk=no \
  --without-aqua --disable-java
make -j6 R
```

The Git checkout includes `SVNINFO` for the R 4.6.2 release. It supplies
the upstream revision when the Git mirror has no SVN metadata.

On GNU/Linux the standard shared-build `R` and `Rscript` launchers reserve
loader capacity for eight additional interpreters when `GLIBC_TUNABLES` is
unset. The executable removes this temporary default before R initialization.
An embedding host or debugger must arrange loader capacity before process
startup. An example setting tested on this host is

```sh
GLIBC_TUNABLES=glibc.rtld.optional_static_tls=16384:glibc.rtld.nns=16 \
  ../r-thread-build/bin/R --vanilla
```

Only snapshot jobs require those isolated interpreters. Direct jobs
run inside the session's original `libR`.
These are **process-startup settings**. `Sys.setenv()` after R starts cannot
increase loader capacity. With stock glibc defaults the seventh worker
failed with a static-TLS allocation error on the development host.
The runtime reports initialization failures and the number of usable workers.
After a loader failure, set `options(threads = n)` to that number or lower
to use the initialized workers. The prototype accepts `options(threads = 1L)` through `8L` and
defaults to two. Workers and loader namespaces live until process exit.

To run upstream checks after a minimal runtime build, also generate package help
and NEWS metadata, as described in [the test guide](../tests/native-thread/README.md).

For an installation alongside an existing R, set a separate `--prefix` at
configure time and run `make` and `make install`. For the Git mirror, supply
the matching recommended package sources or use
`--without-recommended-packages` and a matching package library. Start the new
`bin/R` or `bin/Rscript` by its absolute path.

Use a single-threaded BLAS for the first run. An external threaded BLAS may
start a separate pool in each link map, even for a job that never performs
matrix arithmetic. For pthread OpenBLAS, set `OPENBLAS_NUM_THREADS=1` **before**
starting R. This setting also limits BLAS parallelism on the main thread.

## Choosing a worker count

Keep the inputs fixed as you change the number of workers. This example
estimates π from eight batches of 250,000 random points. The seed belongs
to the batch, so the answer stays the same whichever worker runs it.

```r
trial <- function(i) {
    set.seed(i)
    x <- runif(250000)
    y <- runif(250000)
    4 * mean(x*x + y*y <= 1)
}
reference <- lapply(1:8, trial)
for (n in c(1L, 2L, 4L, 6L, 8L)) {
    options(threads = n)
    times <- replicate(6, {
        t <- system.time(values <- mtlapply(1:8, trial))
        stopifnot(identical(values, reference))
        t[["elapsed"]]
    })
    cat("threads =", n, "  ", 1000 * median(times[-1]), "ms after warmup\n")
}
mean(unlist(reference))  # 3.141506
```

At one thread, `mtlapply()` runs in the session. In three runs of the
[comparison script](native-threads-site/compare.R) on a six-core i7-8700K,
the median time fell from 97.8 ms at one thread to 50.0, 29.1, 29.0 and
23.1 ms at two, four, six and eight. Bootstrapping 200 means from
`faithful$waiting` took 4.09 ms at one thread, 4.40 ms at two,
2.58 ms at four and 2.04 ms at both six and eight.
The script also times individual futures and prints speedups relative
to `lapply()`.
See the [measurements](../tests/native-thread/evidence/examples-668a9d7600/README.md)
for all 15 samples per setting and the effect of resample size.

## R API

```r
options(threads = 4L)
mtlapply(1:8, function(i) {
    s <- 0
    for (j in seq_len(100000L)) s <- s + (j %% 97L)
    s + i
})

x <- rep(1, 1000000L)   # ordinary materialized numeric vector
f <- background(sum, x)
x[1] <- 10             # main interpreter continues; R copy-on-modify applies
wait(f)                # 1000000

f <- background({ z <- 21L; z * 2L })
g <- then(f, function(value, offset) value + offset, offset = 1L)
wait(g)                # 43

left <- background(sum(x[1:500000]))
right <- background(sum(x[500001:1000000]))
wait(left) + wait(right)
```

| Primitive | Behavior |
| --- | --- |
| `background(expr, ..., envir = parent.frame(), shared = TRUE)` | Submit a direct function call or an expression and return a future. Initial pool creation is synchronous. |
| `wait(future)` | Block for the result and cache the value. Deliver unhandled warnings once. Signal a `thread_error` on failure. Ordinary list-based conditions retain their classes, message, call and supported fields. |
| `resolved(future)` | Nonblocking terminal-state check; true for success, failure, or cancellation. |
| `wait_any(futures)` | Return the one-based position of the earliest completed member of a list. An empty list returns `NULL`. Remove handled members before waiting again. |
| `cancel(future)` | Request cooperative cancellation. Return false if already terminal. |
| `then(future, FUN, ...)` | Schedule a dependency without occupying a worker while its predecessor runs. A failed or cancelled predecessor gives the dependent future a `thread_dependency_error`. |
| `mtlapply(X, FUN, ...)` | Run ordinary `lapply` on the calling thread at width one. Parallel batches preserve order, names and list results. Direct batches force additional arguments on demand once in the caller. Each snapshot batch has its own promises. |
| `thread_status(future)` | Report queued, running, succeeded, failed, or cancelled. |
| `thread_info(future = NULL)` | Report pool state and cumulative request counts, or memory, lookup and timing counters for one future. |
| `thread_event_fd(future = NULL)` | Borrow a descriptor for one future or for the whole pool. Do not read or close it. |
| `thread_events()` | Watch multiple futures on one descriptor. Add a future and optional data with `add()`, retrieve completed registrations with `poll()`, and count remaining futures with `pending()`. |
| `thread_poll()` | Service shared lookups, publish completed jobs, drain notifications and release resources in the session. |

In `background(f, x)` the caller evaluates `x` before submission.
In `background(g)` a closure `g` is invoked without arguments. Its body
looks up free variables in its original enclosing environment. Both
forms use the shared heap. Expressions such as `background(f(x))` and
parallel maps use it by default too. In an expression, the worker looks
up both `f` and `x` when needed. To capture an expression as a detached
snapshot, use `shared = FALSE`. To use the isolated evaluator for
expressions and parallel maps, set `options(threads.direct = FALSE)`.
An unsupported operation fails on the selected path.

Waiting preserves the expression's visibility, including on repeated
waits and when a dependent job reads the result. Waiting on a cancelled
future signals `thread_cancelled`. Cancellation is
cooperative through R's interrupt checks. A long primitive may
finish before observing it. It does not terminate an OS thread or jump across
interpreters. After an unreachable future is finalized by GC, it requests
cancellation when no dependent task still needs it. Process cleanup requests
cancellation before draining workers.

Code that deliberately suspends interrupts or repeatedly catches cancellation errors can defer
cancellation and shutdown indefinitely. The backend does not forcibly kill a
worker inside the process.

**Direct jobs.** A continuation inherits the parent's execution path.
For a direct parent, the scheduler passes its adopted result to the
continuation. Additional arguments are eager. A direct worker can
inspect a future with `resolved()` and `thread_status()` or read a
published direct result with `wait()`. A worker can also wait for
an earlier running direct producer or a result awaiting publication.
It holds its slot until it resumes. `thread_info(f)[["waiting"]]` is
1 while `f` is parked in `wait()` or `wait_any()`. Calling `wait()` on a queued job,
the current job or a later running job fails. With `then()` the
continuation uses a slot only once its input is ready.

A direct future holds its result for repeated waits. A continuation
keeps that result alive if the caller drops the parent handle. If the
result is an environment containing the future, R can collect the
cycle once there are no other references or pending consumers.

Within a direct job, `lapply()`, `vapply()`, `mapply()` and
`rapply()` run on that worker. A callback that edits a borrowed
vector gets a private copy.

Direct workers can use `ls()` and `objects()` without forcing a
promise or invoking an active binding. They sort a private copy of
the names. They also support `eapply()` and `as.list()` on environments.
The session selects the names in a shared frame and resolves their
values under the ordinary lookup rules. Hidden bindings are skipped
by default. A selected active binding or unforced user promise in
a shared frame raises a worker error. The names and values are in
place before `eapply()` calls the function.

For `mget(keys, env)` a direct worker can ask the session for several
names in one shared frame at once. The result keeps the requested
order and duplicate names. Any `ifnotfound` callback runs on the
worker before looking up the next name.

Both the session and a direct worker keep the handles read from the
input list until `wait_any()` returns. Positions still refer to those
handles if a native callback later replaces a list element.

In a direct worker, `wait_any(list(a, b))` returns the position of the
first future to finish, including failure or cancellation. If both are
unfinished, at least one must be an earlier running direct job or a
direct result awaiting publication. Either can finish first. Selection
leaves values, warnings and errors for `wait()`.

**Snapshot jobs.** Each future in the captured graph is a dependency, including a reference
inside a closure, list or conditional branch. All must succeed before the
job runs. The worker sees successful futures in `wait()`, `wait_any()`,
`resolved()` and `thread_status()`. The first `wait()` reconstructs
that result. Repeated waits return the same private reconstruction.
The original completion order remains available to `wait_any()` even
after a wait. Selecting an index does not reconstruct any results.
The first failed or cancelled input fails the child even if another input
never finishes. Nested submission, cancellation from a worker and returning
a future handle (including inside a closure) are unsupported.

## Direct evaluation

The build compiles a second copy of selected runtime files. Worker
code uses an interpreter-local context, protection stack, error state,
bytecode stack and allocation pages. The session keeps
its usual exported symbols. A worker can read original object headers,
including those of ordinary large inputs. A worker can change a private
environment and return a closure over it. For a shared assignment the
session takes ownership of the value in place and updates one binding.
Assignments and removals are visible before the job finishes and survive
later errors or cancellation.

Direct workers can join path components with `file.path()`. This uses
the ordinary base primitive and leaves the working directory unchanged.

Direct workers read and change the session's options with `getOption()`
and `options()`. Each call takes effect separately. For example, if two
jobs save and restore the same option, the last restore can overwrite
the other job's change. A local condition handler can handle a warning
without changing the session's `warn` setting.

To update a binding only after a job succeeds, assign the result in the
session with `x <- wait(job)`. See [native calls and shared state](native-thread-effects.md)
for examples of both approaches.

Compact numeric sequences, deferred numeric-to-string conversions
and base attribute wrappers support reads without expanding the
original vector. A data pointer may require private storage. Other
shared ALTREP classes fail on dispatch.

Direct workers can use `order(method = "radix")` and `grouping()` on
integer, logical, double and character columns. They keep row indices
and group boundaries in private storage. The permutation returned by
`grouping()` includes the group ends and maximum group size.

Workers evaluate a supported compiled body as bytecode. They select
the stored expression before execution if a body contains other
instructions. While the session waits, workers look up ordinary
bindings directly, without taking a lock per lookup. They resolve
variables and functions at each use and keep the values they use alive.
Before resuming, the session marks newly borrowed values as shared.
New symbols and lazy loads in already loaded namespaces still need
the session. Lookups can also wait when the caller is running other
code. A read that races with rebinding may see either value. Pass
stable inputs explicitly when ordering matters.

The worker traces private pages independently. The session can collect
young objects concurrently using temporary roots for new loans.
Older generations and possible native mutations require a joint trace.
A worker hands off its surviving pages and large vectors. The caller
publishes completion after adopting those objects. Ordinary native
callbacks on the caller park direct readers. They may submit more work,
but must leave the pause before waiting on unfinished jobs. Parallel
direct maps fail inside these callbacks.

See [the native call contract](#package-author-opt-in) and
[event notification](#event-notification) below for both paths.

## Snapshot evaluation

### Isolated interpreter state

One permanent pthread owns one `dlmopen(LM_ID_NEWLM)` instance of the same
`libR.so`. That instance has its own evaluation contexts, protection stack,
bytecode stack, error state, symbol/cache tables, allocator, and collector.
Upstream R evaluation runs on that thread. Initialization occurs on the owning
thread with asynchronous signals blocked and the correct native-stack bounds.
New workers initialize concurrently. The main interpreter waits for the
requested pool size before queuing a job. Existing workers keep running.
Each link map has its own libc locale and receives a private copy of the
environment before R starts. Worker temporary directories live under the
main session's temporary directory for cleanup at exit. Startup prepares the base,
`stats` and `utils` namespaces from the distribution library. The bridge
resolves references to these namespaces against the receiver's local
function and method tables. This lets `head()` and `tail()` dispatch on
data frames without importing the caller's method table. It records the exact
lazy-load promises, resolves their environment index and locks their database
frames. Only a registered pending promise can fetch its database entry.
A full collection traces the namespace registry and R-visible startup roots
before the runtime's internal roots. The worker locks these reachable
environments once, including namespace metadata and method tables. A
worker-local flag protects their attributes and those of captured frames.
Ordinary private frame locks retain the usual R semantics. Private evaluator
caches, such as the replacement-function cache, stay writable.

This isolates existing global variables without changing exported R data
symbols to TLS or changing `SEXPREC`. It also duplicates runtime metadata and
base namespaces, increasing per-worker memory. It is a backend for evaluating
the API and memory contract, not the final portable state-isolation design.

Already compiled closures and promises retain their bytecode. The bridge
decodes instructions to portable opcode numbers and re-encodes them with the
receiving interpreter's instruction addresses; it never shares threaded opcode
pointers. The caller applies R's first-call JIT policy to the map function
and to statically identified calls to bound closures. It never forces an
unresolved promise to find a compilation target. At JIT level three, the
caller also compiles background expressions that reach R's JIT score
threshold, including loops. Location tables are copied with the bytecode.
Workers interpret any remaining uncompiled expressions and never start a
compiler.

A parallel map captures the function, arguments and input vector in one
graph. Up to four batches per worker share that graph. Each batch has its
own scheduler links, so cancellation and completion release one reference
at a time. Atomic inputs and packed lists use the ordinary `lapply` loop
with an offset and count. For other lists, a worker restores its range using
the same identity table as the function's captured bindings. For a large
graph the collector traces a directory of pages. Restoration allocates
pages only for the nodes it visits, and locks each captured environment
as it finishes filling it. If the function also references the whole
list, the worker restores it in full.
This avoids repeated capture even inside a native callback where borrowing
input storage is disabled.

The caller observes completions as they arrive, cancels pending siblings
on failure and joins successful batches in input order. On both paths,
the map holds its own scheduler references. A successful call releases
the batch records before returning the result. A warning handler can
leave the map early, in which case cleanup cancels unfinished siblings.
If the handler waits for another job or a nested map, the session
continues to evaluate arguments requested by the outer direct map.
An argument itself cannot block waiting for a worker.
When every batch is a packed list of the same type, the result retains
each batch buffer.
An index selects a batch and an offset by the common batch size. The
last batch can be shorter. Joining copies no payload bytes and creates
no individual scalar headers. A subsequent detached submission copies the
batches into one private buffer. Mixed batches contribute references
to an ordinary list, including any `NULL` elements.

### Snapshot object headers

**A worker never reads another interpreter's SEXP header.** Ordinary R reads can
write promises, binding caches, reference counts, and ALTREP state; the GC also
writes object headers. Preserving and marking a foreign SEXP alone would not
prevent these races.

Instead, the bridge reconstructs a graph of local headers from C descriptors
that are read-only during worker evaluation. Identity maps preserve aliases and
environment cycles. Expressions,
list edges, symbols, strings, closures, promises, attributes, and environment
bindings receive local representations. This is graph reconstruction without
serialization; it is not zero-copy sharing of complete R objects.

Lists of more than 16 plain scalars of one numeric, logical, complex or
raw type use a contiguous payload. The first capture packs the values.
Receivers create local scalar headers on demand and retain them in a paged
cache for the lifetime of the list. Forwarding the list can reuse the same
payload. Before forwarding from the caller, the bridge checks cached elements
for changes made through native pointers. A list write materializes a private
vector. An element with attributes or a different type keeps the entire
list on the general graph path. Packing keeps a large scalar map from
exhausting the one-million-node limit on general snapshots.

Large ordinary integer, real, logical, complex, and raw vector **payloads** are
borrowed. The originating R object is preserved and marked nonmutable; its
collector can operate independently because the receiver only accesses its
stable element storage. Receiver-local ALTREP headers supply accessors. Writable
access materializes a private vector.

Matrix products and row and column summaries request read-only input pointers.
The reference BLAS shipped with R was tested. External BLAS libraries and
their thread settings need separate validation. For ordinary vectors inside
base attribute wrappers, the bridge pins the backing vector or the first
wrapper that has locked its backing storage.

For a large ordinary character vector, the origin builds one index of
distinct string byte spans and encodings. Workers intern elements on demand
in their own string caches. The receiver roots only the pages of string
headers that it reads. The index is reused across live submissions and
forwarded results. A native write to the original requires a copy of each
distinct string, including its terminating zero, before releasing the root.
The shared byte counter includes those distinct encoded lengths. The initial
index is charged to the first submission, which takes linear time.

Small constants (at most 16 elements) are copied. Unexpanded compact sequences
transfer their length, start and step. Expanded sequences are copied into
detached storage. Small strings and graph edges
are reconstructed. Memory counters distinguish initially borrowed bytes from
snapshot storage; they are not total-process RSS or a guarantee that subsequent
native-boundary detachment will never copy.

`worker_copy_bytes` counts the bytes copied when a worker first requests a
writable pointer to an input view or materializes a character or list pointer array.
Duplicate headers can share the original lease until either needs writable
storage. The counter excludes string interning, allocations for computed
values and input copies already counted at submission.

### Lifetime and result transfer

Each large buffer has an atomic reference count. The origin's identity
table doubles as the collector's root set. Several tasks can pin the same
vector without adding cons cells to R's preserve list. The collector traces
the table directly. Only the origin changes it, so collection needs no
scheduler lock.

Input and result graphs and each main-thread ALTREP view hold independent
references. The origin can release its last reference immediately. A last
drop elsewhere queues a record embedded in the buffer. The root stays live
until its owner processes the record and frees the storage.

Worker-created large, ordinary materialized atomic-vector results return through
the same bridge without copying their payloads. Forwarding a view retains its
buffer directly, so intermediate task records, unrelated data and wrapper
objects can be collected. Copy-on-write materialization remains local.

The pool has a FIFO of runnable jobs. Submission links a job to each
distinct predecessor. It joins the FIFO when its last input becomes
available. Each edge keeps the predecessor's graph alive until the child
finishes. Failure and orphan cancellation propagate iteratively under the
scheduler mutex, without recursive calls or consuming worker slots.
Each dequeue can wake another idle
worker. Origin-specific release queues wake only their owning workers.
The main thread uses a separate condition variable for waits.

The scheduler keeps both input and predecessor graphs alive until result
capture finishes. Worker views borrow for this interval. A private task
identity prevents a stale wrapper from dereferencing a former job's buffer.
Completed reads can release input storage immediately, without waiting for
worker GC. Workers use normal allocation-triggered GC and deferred idle GC.

### Captured and private state

Submission captures the lexical bindings referenced by the expression and
referenced closures. Captured environment bindings are locked in the receiver.
The task runs in a new mutable child environment. New environments and local
closure state support ordinary mutation and local `<<-`. The worker's persistent
global environment is locked to prevent state leaking through fallback global
assignment. A direct local assignment in a block shadows an outer data
binding for subsequent statements. Its right-hand side, conditional
assignments and scopes with explicit removal are scanned conservatively.

Ordinary unforced promises are reconstructed, including their code and captured
environment. They are forced privately if used. Capturing a promise does not
force the original promise on the main interpreter. A reference to `..1`,
`...elt()`, `...length()` or `...names()` captures the enclosing `...`
binding unless a local variadic function supplies it. Side effects that
reach captured bindings are rejected.

A literal `pkg::name` can import a resolved
export from an already loaded package. This walks the export mapping and its
lexical dependencies and gives the job its own lookup table. Capture never
forces a lazy package promise or runs a package loader. A caller may need to
resolve those dependencies first. A continuation receiving a closure also
receives its imports. Arbitrary native symbols cannot cross the bridge.

An unmasked call to `get("x")`, `get0("x")`, `exists("x")` or
`do.call("f", args)` captures a literal first argument in the default
lexical search path. This includes `mget(c("x", "y"), inherits = TRUE)`.
Capture does not evaluate computed names or inspect an explicit target
frame. `eval()` sees only captured and worker-local bindings. Quoted names
alone do not request capture.

S3 dispatch uses the worker's base method table and methods visible in
the reconstructed or task-local environments. A literal
`UseMethod("label")` in a user-defined generic captures functions and
delayed bindings named `label.*` in its lexical and submission frames.
This includes `label.default` and methods reached by `NextMethod()`.
Higher-order functions calling the generic from base use the captured
global frame when S3 lookup reaches the global environment. Worker-local
methods still take precedence. Package registration tables and methods
for computed generic names are not imported. The base method table retains
its lazy bindings. Data frames, frequency tables, numeric summaries,
`grouping()` results, factors, ordered factors, dates, timestamps,
durations, formulas, terms, QR decompositions, eigendecompositions and
linear and generalized linear models can cross the bridge, including
their summaries and the family closures in a GLM. A formula captures its transformation
functions in its lexical environment. Application-specific classes and S4
remain unsupported. Debugging source-file attributes are omitted.

Snapshot workers have separate session options. Direct and snapshot
jobs start unseeded. Each parallel call of `FUN` also starts unseeded,
including on a worker that just finished another input. An explicit
`set.seed(i)` initializes a private stream for the call. Nested calls
such as `lapply()` keep drawing from it. Mersenne-Twister and L'Ecuyer-CMRG use R's
default normal and sample kinds. No worker writes `.Random.seed`. A
continuation starts a new job. For reproducibility across pool widths,
pass a seed with each input and call `set.seed()` inside `FUN`. At width
one, `mtlapply()` retains normal serial RNG side effects.

The [proposal for automatic RNG streams](native-thread-rng.md) describes
how a session seed could drive a reproducible map across worker counts.
It has not been implemented.

Error messages, deferred warnings, GC reporting, timing and torture
controls are reset after each job, including after a nonlocal exit.
The first `wait()` on a future signals that job's unhandled warnings on the
main interpreter, using the caller's warning policy. A dependent job receives
only its predecessors' values. Console output is not forwarded.

### Native and process effects

At worker startup the runtime replaces unsupported entries in that worker's
private primitive dispatch table with one error handler. Ordinary serial and
worker evaluation use the upstream dispatch path. Arbitrary native calls,
process-global effects, package loading, graphics and unaudited callbacks are
rejected. The worker can use the LAPACK module from its R installation and
selected registered routines in the distribution's `stats` library. These
include distributions, covariance, complete cases, model frames, design
matrices, least squares, binomial link and deviance functions, optimization,
root finding and numerical integration. The binomial routines use read-only
access to the original vectors and write to new output vectors.
Callbacks from `optim()`, `optimize()`, `uniroot()` and `integrate()` run
in the same worker as the numerical routine and follow the same effect
policy. Simulated annealing requires an explicit seed in that job.
Workers can compute bins and frequency tables with `cut()`, `tabulate()`
and `table()`. Radix ordering reads numeric and logical keys in place.
It uses private storage for tie groups and a worker-local table of
string pointers for character keys.
The worker checks routine identity and arity.
The `.External` and `.External2` interfaces share a registration type, so
the worker also checks the calling convention.

### Package author opt-in

The [rlang and matrixStats examples](../tests/native-thread/integration/packages/README.md)
show two ports built with stock R. Six predicates need only a registration
table. Row and column medians also need read-only access to the input and
private scratch storage. Neither patch is part of the downloads.

**Direct workers.** The session's initialized DLL can export the
following constant arrays with default visibility.

| Entry point | Registration type | Opt-in table |
| --- | --- | --- |
| `.Call` | `R_CallMethodDef` | `R_ThreadSharedMethods_v1` |
| `.External` | `R_ExternalMethodDef` | `R_ThreadSharedExternalMethods_v1` |
| `.External2` | `R_ExternalMethodDef` | `R_ThreadSharedExternal2Methods_v1` |

Each entry must match the normal registration by name, address and
arity. Only the external conventions allow variadic registration
with `-1`. End each table with `{NULL, NULL, 0}` and pass the registered
symbol. The session pins the DLL from authorization until the job's
result or cancellation is published. The package author certifies
that the routine and its dependencies are reentrant in the same DLL.
The supported R API is deliberately small.

* Use `PROTECT`, `UNPROTECT`, `PROTECT_WITH_INDEX`, `REPROTECT`,
  `Rf_allocVector`, `Rf_allocMatrix`, `Rf_mkNamed`, `Rf_duplicate`,
  `Rf_shallow_duplicate`, `Rf_ScalarReal`, `Rf_ScalarInteger` and
  `Rf_ScalarLogical` to construct ordinary vectors and lists.
  `R_alloc` supplies scratch space for the duration of the call.
* Use `XLENGTH`, `LENGTH`, `Rf_length`, `Rf_asInteger`, `Rf_asReal`, `Rf_asBool`,
  `Rf_getAttrib`, the typed `*_ELT` readers, `DATAPTR_OR_NULL` and
  read-only vector pointers such as `REAL_RO` for reads. The matrix
  code uses `Rf_isFactor`, `Rf_isNull`, `Rf_isMatrix`, `Rf_nrows`
  and `Rf_ncols`. Use `REAL`, `INTEGER`, `LOGICAL`, `COMPLEX`, `RAW`,
  `Rf_setAttrib` and the `SET_*_ELT` setters only on private output vectors.
* Use `R_getVar`, `R_getVarEx` and `R_existsVarInFrame` for lookups.
  Use `Rf_defineVar`, `Rf_setVar` and `R_removeVarFromFrame` to change
  bindings. A shared assignment publishes the whole value, including
  its attributes and nested objects. Finish writing it before the call.
* Pass a symbol to `Rf_GetOption1` to read an option. Treat values
  borrowed from the session as read-only.
* `Rf_isNumeric`, `Rf_coerceVector` to double on numeric vectors and
  `SHALLOW_DUPLICATE_ATTRIB` from one vector to a private vector support
  vectorized math. Coercion may return the original, read-only input.
* `Rf_error`, `Rf_errorcall`, `Rf_warning`, `Rf_warningcall` and
  `Rf_warningcall_immediate` run worker condition handlers. For an
  unhandled warning, a negative `warn` suppresses it and `warn >= 2`
  converts it to an error. Otherwise the session receives it on first
  wait, including immediate warnings. `R_CheckUserInterrupt` checks cancellation and allows the
  session to park this worker. `R_CheckStack` and `R_CheckStack2`
  use the current worker's stack bounds.
* The constants `R_NilValue` and `NA_INTEGER` have session identity.
  External routines can traverse the evaluated argument list with
  `CAR` and `CDR`. The first element identifies the routine.
  Construct calls and pairlists with `Rf_cons`, `Rf_lang3` and
  `Rf_allocList`. Use `SET_TAG`, `SETCAR`, `SETCDR` and `SETCADR`
  through `SETCAD4R` only on private cells. A private head can still
  have a shared tail.
  Direct writes to the session's console through `Rprintf` and
  `REprintf` terminate the job. Use a condition or return a value.
* `Rf_eval` re-enters the same worker. Keep arguments and intermediate
  results protected across the call. R errors and cancellation can
  unwind the native routine. Worker restrictions apply to callbacks.

The bundled `stats` library opts in vectorized density, distribution and
quantile calls except the signed-rank and Wilcoxon families, which
maintain mutable global tables. Its covariance and correlation
code uses the public API to reach the worker's own protection stack.
This supports `var`, `sd` and Pearson covariance and correlation.
The QR solver in `.lm.fit`, `lm.fit` and `lm.wfit` uses private work arrays.
The variadic `complete.cases` routine traverses its argument list in the
worker and reads the original columns.
The formula method for `terms` expands interactions and `.` with
call-local state, including when the caller uses the same formula.
`model.frame` calls R for row selection and missing-value handling.
`model.matrix` reads the original columns and evaluates contrasts in
the worker.
A returned `lm` fit keeps its formula environment. Later predictions
can see a rebinding of a transformation function in that environment.
After `set.seed()` in the job, the registered generators draw from a
private stream. This includes normal, uniform, Poisson, binomial,
gamma and multinomial draws. `GetRNGstate`, `unif_rand`, `norm_rand` and
`PutRNGstate` use that stream. See
[the registration table](../src/library/stats/src/init.c).

Direct calls to `solve`, `svd`, `eigen`, `chol` and LAPACK QR use the
session's [bundled module](../src/modules/lapack/Lapack.c). The session
loads it on demand and verifies the module's worker dispatch table.
An active job pins the DLL through publication. Applying Q copies the
factorization during concurrent evaluation to protect shared reflectors.
These tests used the bundled BLAS and LAPACK. Check reentrancy and
thread counts separately when linking other implementations.

Audit the entire call tree. Unlisted functions may still use session
state. Do not retain R pointers beyond the call, hold a borrowed data
pointer across a checkpoint, write to inputs or use mutable exported
globals. Cancellation can exit a routine directly.
See `native_worker` and `native_make` in the stock-built `nativecompat`
fixture. Registration requires trusting the package's native code.

**Snapshot workers.** The following contract covers a private DLL copy.

On Linux/glibc a package can export a second, read-only table from its DLL
using the standard `R_CallMethodDef` type. It must still register the same
routines normally in `R_init_<package>`. Existing R releases ignore this
extra symbol. The fixture under `tests/native-thread/fixtures/nativecompat`
builds with stock R and includes a routine omitted from this table.

```c
#include <R_ext/Rdynload.h>
#include <R_ext/Visibility.h>

const R_CallMethodDef attribute_visible R_ThreadCallMethods_v1[] = {
    {"native_apply", (DL_FUNC) &native_apply, 2},
    {NULL, NULL, 0}
};
```

Capture uses the loader's registered symbol to identify the DLL, name,
address and fixed arity. The DLL itself must export the table and the
entry must match the registration. Only the path, name and arity travel
to the worker. Its loader maps the DLL privately, checks that it links
to that worker's libR, resolves the entry again and keeps the DLL resident.
Both interpreted and byte-compiled calls check the local address and arity.
The runtime never accepts a routine name supplied as a string to `.Call`.

This is an explicit trust decision by the package author. The routine must
work without the package's `R_init_*` or `.onLoad` running in the worker.
Library constructors, destructors and dependencies must be safe in multiple
link maps. R objects, function pointers and interpreter state must stay
within their own interpreter. Do not retain inputs between tasks, write
through borrowed pointers, call process-global APIs or assume that another
package has registered callbacks. The runtime cannot verify these properties
of arbitrary machine code. Do not unload or replace the installed DLL
during the session. Packages without this declaration continue to work
in the main interpreter under the usual ABI.

The stock C condition APIs `R_tryCatchError()`, `R_tryCatch()` and
`R_withCallingErrorHandler()` work in an opted-in routine. Their internal
callback bridge accepts only records created by those APIs, so an arbitrary
external pointer cannot be used as a callback record.

### Main interpreter and native callbacks

The main interpreter can keep running ordinary R code. Before an unaudited
native callback it pauses dispatch and requests a checkpoint from active
readers. Each graph records the newest generation of main-heap buffers it
references. At dispatch the scheduler checks the job's own input and each
predecessor result against the current generation. Once every reader has
paused or finished, the caller redirects each remaining buffer to one
immutable copy, releases its root, advances the generation and resumes
the readers. Queued jobs, live readers and retained results all keep their
original values even if the native code writes through a raw pointer.

The evaluator checks for a pause at its existing interrupt checkpoints.
Element and region methods consume pointers within the call. A raw data
pointer can stay live through a nested R call. The worker records that
exposure and preserves it across nested evaluation. It can clear the
record when the dispatching expression returns or the bytecode loop
reaches an instruction boundary. A jump out of the borrowing activation
also clears the record before the handler runs. A jump caught inside the
activation keeps the outer borrow live. Only a worker with no outstanding
pointer can pause. A long primitive or an extension retaining a pointer
during an R callback can still delay a native write. Task teardown clears
the record on all exits.

The gate includes native calls, custom ALTREP methods, C finalizers, user database
callbacks, S4 method-provider callbacks, and nonstandard host/event callbacks.
Known core/bridge ALTREP classes and finalizers are trusted by identity so normal
main-thread loops and GC do not wait for workers. Native reentry is tracked across
nonlocal exits. In snapshot mode a submission from a native callback takes a detached
snapshot even if shared inputs were requested. This also applies to
`mtlapply()`. It copies even previously imported views at capture time.
A continuation inherits the effective policy. Native callbacks wait only for jobs that may borrow main-heap
storage, including transitively through a dependency. Detached jobs continue
running. Only shutdown waits for all workers. Sessions with
live custom native connections or custom-allocated vectors reject submission.

On a returned view, an unaudited callback's first data pointer request
materializes a private vector even for read-only access. A later writable
request must return the same address. The optional pointer query returns
`NULL` until the private vector exists. This keeps the original immutable
storage available to continuations.

This is a correctness policy for the supported runtime, not a security sandbox.
Arbitrary native code can bypass any in-process protection. Existing native code
that starts unsupervised threads and retains/writes R pointers is outside the
supported contract.

### Event notification

A nonblocking close-on-exec pipe signals shared requests, completed work
and releases. For direct calls, watch `thread_event_fd()` in addition
to any per-future or set descriptor and run `thread_poll()` on wakeup.
The session must be able to service the worker before it finishes.
It coalesces notifications when full and retries interrupted writes. R's
ordinary input loop drains the pipe. While the session is blocked in
`select()` at the standard console or in `Sys.sleep()`, workers can
read ordinary bindings without waking it. R finishes those reads before
handling input or an interrupt. A future can still need the session to
load a function or update a binding. A host with its own event loop can
[let workers read while it waits](../tests/native-thread/integration/README.md).

An event loop can use `thread_event_fd(future)` for independent subscriptions.
The runtime allocates a Linux eventfd only on request. Registration and the
terminal transition use the same mutex, so the descriptor stays readable even
for late subscribers and when R drains the pool pipe. Watch it once for
readability and call `wait(future)` on the main interpreter. Keep the future
reachable until the callback runs. Its finalizer closes the descriptor.

For multiple futures, `events <- thread_events()` creates an independent
set with one eventfd, regardless of how many futures it watches. Each
`events$add(future, data)` keeps both arguments alive until `events$poll()`
returns the data. The default data is the future itself. The scheduler
links one subscription to each distinct future in the set. Completion
moves that subscription to the ready list without allocating or calling R.
Only the transition from zero to one ready future writes to the descriptor.
It stays readable until the last completion is removed. The event set's
R handle keeps the futures and data alive. Repeated registrations add
one value at a time. Polling returns those values in registration order
for each future, including `NULL`. There is no ordering guarantee across
futures. A direct job can call `events$pending()` to count distinct
watched futures. Registration and delivery run in the session.

Direct expressions keep their enclosing environment alive for lookup.
If that environment holds the set or its futures, returning from the
submitting function can leave the jobs reachable. Call `cancel()` when
abandoning work that might run indefinitely.

The [Shiny and Plumber spike](../tests/native-thread/integration/README.md)
uses `later::later_fd()` to resolve promises in the main event loop.
Return a future from a Shiny `ExtendedTask`, a renderer such as
`renderText()`, or a Plumber handler or hook. Read
reactive values and request objects on the main thread first. Direct
jobs can use `background(f, x)` with the patch for later 1.4.8, which
releases the pause during its native wait. Use
`background(expr, shared = FALSE)` to permit progress alongside native
callbacks. This explicitly pays the snapshot cost at submission. For
repeated requests, store `dataset <- background(rows, shared = FALSE)`
at startup and use `background(wait(dataset)[i], shared = FALSE)` in the
handler. Each worker reads the same detached buffer. The scheduler handles
the dependency even if the dataset is still being prepared.

## Known limits and next work

1. Extend direct evaluation to more workloads. Snapshot jobs still depend
   on glibc loader capacity. The experimental build targets Linux.
2. Audit primitives that cache, mutate or retain state. Expand class
   dispatch, namespace support and dynamic evaluation on the shared heap.
3. Extend the audited native-routine set and test more third-party binaries.
   Compatibility on the calling thread does not establish worker safety.
4. Validate the event-loop adapters under sustained application traffic and
   test more embedding hosts. Measure when the native barrier stalls the caller.
5. Measure fragmented adopted pages and short-job overhead. Snapshot
   metadata is reconstructed and some boundaries intentionally copy.
   Loader instances stay resident until process exit.
6. Extend platform, stress, sanitizer, package, and performance coverage. Current
   tests cannot prove absence of all races, and serial overhead remains a
   measured engineering target.

The pool cannot be reused after `fork()`. Inherited callbacks/handles fail safely
or retain unreachable pool resources in the child rather than locking inherited
mutexes or consuming the parent's notification pipe. Start a fresh R process
for combined fork/thread workflows.

See `native-thread-validation.md` for the exact tested build, results, and
remaining gaps. The source is intended as a concrete handoff for continued work.
