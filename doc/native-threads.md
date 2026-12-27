# Native threads in R 4.6.2

This experimental fork runs R code on several native threads in one
process. It adds two ways to start work. Use `mtlapply()` for independent
calls and `background()` for a future you can collect later.

[Downloads and examples](https://t-kalinowski.github.io/r-source/) ·
[Implementation](../PROJECT.md) ·
[Validation](native-thread-validation.md) ·
[Package comparison](../tests/native-thread/compatibility/README.md)

## Build

Use Linux with glibc, GNU make and the
usual R build dependencies. For a minimal build from the Git checkout,
run these commands from the repository root.

```sh
mkdir ../r-thread-build
cd ../r-thread-build
../r-source/configure --enable-R-shlib --with-x=no \
  --without-recommended-packages --with-readline=no --with-tcltk=no \
  --without-aqua --disable-java
make -j6
bin/R --vanilla
```

The checkout includes `SVNINFO` for R 4.6.2. Building a shared `libR`
lets you use embedding hosts. The standalone executable supports the
same workers. For a separate installation, set `--prefix` at configure
time and use `make install`. The [distribution build](../tools/native-threads/README.md)
includes the matching recommended packages. On Apple silicon and Windows
x64 the instructions use Linux containers.

Start with a single-threaded BLAS. If you use pthread OpenBLAS, set
`OPENBLAS_NUM_THREADS=1` before launching R. Additional BLAS threads
compete with workers for the same cores.

## Map over inputs

```r
options(threads = 4L)
x <- rep(1:4, 250000)
count <- function(i) sum(x >= i)
counts <- mtlapply(1:4, count)
stopifnot(identical(counts, lapply(1:4, count)))
```

A worker claims one index, calls `FUN` and takes the next available
index. A faster worker can process more inputs. Results keep the input
order and names. Arguments in `...` are lazy, as in `lapply()`. The
caller evaluates a supplied argument when an input first needs it.
Other inputs share its value. The order of first use can vary.
Unused arguments stay unevaluated, including on empty input. An
argument can call `wait()`, even when every input running so far needs
that argument. A child future or another input can first request an
argument through a shared closure. While the map is active, the session
or worker that called it evaluates the argument on its own random
stream. If a restart or interrupt leaves the expression before it
returns, the requesting child receives an error.

If argument matching rejects an extra argument forwarded through
`...`, the error reports the original expression without forcing
the promise. This also applies to ordinary serial calls in this build.

The default width is two. Set `options(threads = n)` with `n` from 1
through 8 to limit concurrent work. Increasing the width lets queued
jobs start without another submission. A smaller width takes effect
as workers yield or finish. Existing threads stay available to resume
suspended calls. At width one and for empty input, `mtlapply()` uses
the ordinary `lapply()` evaluator in the calling session. At width one
`background()` still runs on a worker.

A worker that calls `mtlapply()` runs the inner loop itself. This
also works when every worker is busy. Each inner position gets its
own random stream, just as it would at width one.

Here a child first reads `value`. The worker running `forward()`
evaluates `x` once, even though each input starts a separate child.
That worker can wait for the future that supplies `42L`.

```r
child <- function(i, value) wait(background(value))
forward <- function(x) mtlapply(1:2, child, value = x)
job <- background(forward(wait(background(42L))))
stopifnot(identical(wait(job), list(42L, 42L)))
```

If two readers request the same argument while it is being evaluated,
R follows direct forwarding through `...`, positions such as `..2`
and local names, even across several calls. It does not trace
dependencies in arbitrary expressions.

### Choosing a worker count

Try widths from one up to the number of physical cores available to R,
with a maximum of eight workers.
Time the whole call, including collection. Keep the input and total work
fixed and check that all answers agree. A job has to do enough work to
cover wakeup, private allocation and result publication. A single long
call to `FUN` can set a lower bound on elapsed time.

The [timing script](native-threads-site/compare.R) includes a simulation,
a bootstrap, arithmetic loops, uneven work and tiny calls. The
[measurements](../tests/native-thread/evidence/examples/README.md)
compare widths one through five on the same host.

## Futures

```r
x <- rep(1:4, 250000)
job <- background(sum, x)
x[1] <- 10L
root <- then(job, sqrt)
stopifnot(wait(job) == 2500000, sum(x) == 2500009,
          wait(root) == sqrt(2500000))
```

* `background(f, x)` selects the function and evaluates the supplied
  arguments in the caller. The worker receives those values. The normal
  copy-on-modify rules let it keep reading the original vector.
* `background(f(x))` evaluates the expression in a new frame with
  `envir` as its parent. The worker looks up `f` and `x` at runtime.
  The default parent is the calling environment. A bare name bound to a
  closure, `background(g)`, calls `g()`. Use `background({ g })` to
  return the closure.
* `then(job, FUN, ...)` queues the continuation when `job` succeeds.
  Its first argument is the result. The caller evaluates extra arguments
  at submission. A failed or cancelled parent gives the continuation a
  `thread_dependency_error`. It occupies no worker while waiting.
* `resolved(job)` includes success, failure and cancellation.
  `thread_status(job)` reports the state. `wait(job)` returns the
  result with its original visibility or signals a `thread_error`.
  Unhandled warnings are delivered once, on the first session wait.
* `wait_any(jobs)` returns the index of the earliest completion, or
  `NULL` for an empty list. Retrieve that job with `wait()` and remove
  it from the list before selecting again.
* `cancel(job)` requests cancellation. Code in a native routine must
  reach an interrupt check or return before the worker can respond.
  Waiting on a cancelled job signals `thread_cancelled`.

### Futures inside a worker

A worker can call `background()` and `then()`. The jobs it submits are
its children. A child can run on another worker, and a caller can
return a future for the session to wait on later. With one worker,
the caller releases its slot when it needs to wait for a result.

```r
old <- options(threads = 1L)
parent <- background({
    x <- 40L
    child <- background(identity, x)
    x <- 2L
    wait(then(child, function(value) value + x))
})
stopifnot(identical(wait(parent), 42L))
options(old)
```

The child receives the supplied value `40L`. The continuation looks
up `x` in the enclosing frame and finds `2L`. To finish the wait, the
worker runs the child first and the continuation once the session
publishes the child's result.

A worker can wait for any future, including a later submission.
When the caller parks, a requested job that is ready to start gets
the released slot ahead of calls waiting to resume. For `wait_any()`
the preference applies to one eligible job. It ends if another result
arrives first or the caller is cancelled. A waiting call resumes
on the same OS worker, which may have run other
jobs or map inputs in the meantime. A busy worker can yield at an R
interrupt check or between map inputs. While holding exclusive access
or calling back on the session thread, a worker can only read completed
results. This restriction also applies to a map argument requested
during that period. If the session owns the argument, it can evaluate
it on its own random stream with a separate handler stack. Handle
warnings and messages inside the supplied expression in this case.
If another worker owns the argument, that worker is paused. A first
read raises an error that the reader can catch. Reading a value the
owner has already computed still works.

Checking `resolved()` or `thread_status()` can
serve an argument request but keeps the worker's slot occupied.

Workers can handle errors from `wait()` with `tryCatch()`. A circular
wait can last indefinitely. Use `cancel()` to interrupt a waiter.
A child with its own live future keeps running, even on the same
worker. Retain its future to cancel it separately or collect its
result and warnings in the session.

Each suspended call retains its own C and bytecode stacks, the
protection stack set by `--max-ppsize` and all reachable R objects.
Each evaluation reserves 16 MiB of address space for the C stack.
Linux allocates physical memory as the evaluation uses the pages.
A worker can start another job on the stack of a completed call.
Each job starts with fresh interpreter state. Resuming a parked call
switches back to that call's own stack and interpreter.

A busy worker can keep two sets of stacks for reuse. Before sleeping,
it releases the spare and keeps one set. Pages touched by a deep
call on the retained stack can stay resident after `gc()`.
`Cstack_info()` reports the current call's C stack usage and evaluation
depth, excluding other calls parked on the same worker.
For a long sequence of dependent calls, build a chain with
`then()` and wait once on the last future. Each predecessor returns
before the next call starts. The [stack test](../tests/native-thread/nested-depth.R)
exercises both patterns with a single worker.

## Shared state

Each use of a free variable follows R's lexical scope. Once a search
reaches `.GlobalEnv`, the session and workers can reuse the
[location of the binding](native-thread-effects.md#reading-a-shared-binding).
Each lookup reads its current value. Workers can read ordinary bindings
without taking a lock per lookup, even while the caller runs R. A job
can keep using a value after the binding changes.
Environments retain their identity.

```r
out <- new.env(parent = emptyenv())
jobs <- lapply(1:4, function(i) background(function(k) {
    out[[as.character(k)]] <- list(index = k, square = k * k)
    NULL
}, i))
invisible(lapply(jobs, wait))
stopifnot(out[["3"]]$square == 9L)
```

The session applies each assignment or removal separately. This works
for ordinary bindings in shared environments, including `.GlobalEnv`.
A racing read may see either value. Two workers doing `out$n <- out$n + 1`
can both read the same value. To publish only after success, assign
`out$result <- wait(job)` in the caller. Completed assignments survive
errors and cancellation.

When readers only need the final values, return them from the map and
fill the environment in the caller with `list2env()`. In the
[200-draw bootstrap](../tests/native-thread/evidence/examples/README.md#when-can-the-cache-wait)
we also set the progress option once at the end. Together these changes
avoided 400 session requests from the workers. Other readers may see
individual writes as the caller fills the environment.

`getOption()` and `options()` use session settings, including `warn`.
`setwd()`, `Sys.setenv()` and locale changes also affect the process.
Changing the character locale while jobs are active is unsupported.
See [native calls and shared state](native-thread-effects.md) for
examples with closures, computed names and the C API.

### Random numbers

Set the seed once before the map. Each position gets its own
L'Ecuyer-CMRG stream, including when a single worker handles multiple
inputs or the map runs in the calling session.

```r
bootstrap <- function(n) {
    old <- options(threads = n)
    on.exit(options(old))
    minutes <- faithful$waiting
    set.seed(42)
    mtlapply(1:200, function(i) mean(sample(minutes, replace = TRUE)))
}
stopifnot(identical(bootstrap(1L), bootstrap(4L)))
```

By default each nonempty map, future or continuation consumes six
uniform draws from the caller at submission. This also applies if the
job never draws or is cancelled. Automatic streams support a
Mersenne-Twister or L'Ecuyer-CMRG parent. `set.seed(i)` inside the job
resets its own stream, so repeating the same seed repeats the sequence.
An ordinary `lapply()` uses one sequential stream and generally gives
different results.

Use `options(threads.rng = "explicit")` to skip the reservation and
require a local seed before a draw or an unreviewed worker native call.
Code that explicitly reads or changes the global `.Random.seed` binding
switches subsequent draws in that invocation to the session generator.
See [random numbers in threaded R](native-thread-rng.md) for details.

## One heap and local collection

A worker runs the same evaluator and bytecode as the session. It has
its own protection stack, handlers and evaluation frames. Each evaluation
uses a separate area in R's heap. A worker reuses idle areas across
calls. Allocating a small object advances a local pointer and marks
the slot private. When the area fills, that worker traces its own roots
and stops at shared objects. Other workers can keep computing.

At completion the worker releases private access to all remaining
allocations together. The session links them into its young generation
without moving them or tracing the result. Dead temporaries stay there
until collection. Assigning to a shared binding during a call still
requires tracing the assigned value. A returned closure can keep its
frame alive on a page where the next call allocates a temporary list.
Large vectors keep their separate allocations. If local collection
reclaims a vector, the worker can reuse its storage for another vector
of the same byte size, even of a different type.

For a parallel map the session allocates the result list once. Each
worker stores its answers directly at the claimed indices. The list
stays hidden until all workers finish. If the call fails or a warning
handler exits early, the runtime keeps the list alive until the last
runner stops using it.

The limits set by `mem.maxVSize()` and `mem.maxNSize()` apply to
the session heap. A worker can allocate more in its private area.
If accepting pending results would fill the heap, a full collection
counts the objects each answer would add to the live set. A completed
call no longer keeps its inputs alive on its own. The session fails
a future or map whose answer still cannot fit. Repeated calls to
`wait()` on a failed future report the error again.

During a call the worker can catch an error from assigning a value
that would exceed a heap limit. The old shared binding remains in
place. Switching to the session heap for exclusive access can also
fail, since all live objects in the worker's frames have to fit.
Releasing a large private object can allow another attempt to succeed.

Every session collection pauses workers and traces all their stacks.
A partial collection returns dead young slots to idle workers. A full
collection also redistributes free slots on older pages. Calling
`gc()` from any thread reports live cells across the heap and counts
shared objects once. Calling `gc(reset = TRUE)` from any thread resets
the same peaks. Compare `thread_info()` before and after a call to see
new pages (`worker_pages`), worker requests for collection
(`worker_collections`), reused vector blocks (`worker_vector_reuses`)
and session passes with active jobs (`joint_collections`). The time
waiting for workers to stop (`gc_wait_seconds`) and time spent collecting
while they are stopped (`gc_pause_seconds`) are measured separately.

## Worker limits

Shared writes require coordination. Loading a namespace requested by
`::` takes place in the session. Preloading keeps that work out of the
first call.

During concurrent execution a worker can read metadata for an active
binding, but cannot trigger a shared getter or setter. It can force an
ordinary shared promise with exclusive access. Supported shared ALTREP
objects include compact sequences, deferred numeric strings and base
attribute wrappers over supported storage.

Use a fresh process for experiments. Live custom connections and
custom-allocated vectors prevent submission. A worker cannot unload a
DLL. A forked child cannot use an inherited pool or its futures.
Changing the width alone does not start the pool. If the parent has
never started one, a child created by `parallel::mcparallel()` can
start its own. This check relies on the standard `fork()` handlers
and on the native call returning before the child runs R code.

### Existing package binaries

Leave `options(threads.native = "auto")` at its default to try an
installed package. An unreviewed native routine runs on the session's
operating system thread. It still sees the calling job's environment,
handlers, random stream and local allocation area. The other
interpreters resume after that call. If an operation needs the session
allocator, R publishes reachable objects and keeps peers parked through the
end of that future or map input. The operation runs once. Completed
effects survive errors.

Check `thread_info(job)[["exclusive"]]` after `wait(job)`. A value of
one means the job needed exclusive access at some point. `host_calls`
counts handoffs that ran on the session thread. `promoted` is one if the
job needed the session allocator for the remainder of its invocation. The
pool reports `exclusive_jobs`, `host_calls` and `promoted_jobs`. These
counters alone do not establish simultaneous execution. See the
[package study](../tests/native-thread/compatibility/README.md).

If you have reviewed a routine and its dependencies for concurrent use,
you can select the existing registration without rebuilding the package.
For example, the [test DLL](../tests/native-thread/fixtures/threadpolicy)
registers a callback that evaluates a zero-argument R function.

```r
library(threadpolicy)
calls <- getDLLRegisteredRoutines("threadpolicy")$.Call
old <- options(threads.native = list(calls$native_callback))
job <- background(native_callback(function() 6L * 7L))
options(old)
stopifnot(identical(wait(job), 42L), thread_info(job)[["exclusive"]] == 0)
```

R checks the registration and DLL, so matching a routine name is
insufficient. The list extends the default policy for registered
`.Call` and `.External` routines. R captures the option at submission.
Raw addresses, `.C` and `.Fortran` still run on the session thread.

**Do not use `threads.native = "concurrent"` for general package work.**
It permits all registered calls through these interfaces. An extension
can use the public R API correctly and still have a shared scratch
buffer, a process-wide cache or a dependency on its initialization
thread. The result can be silently wrong or the process can crash.

### Package author opt-in

The [rlang and matrixStats examples](../tests/native-thread/integration/packages/README.md)
show two ports built with stock R. Six predicates need only a registration
table. Row and column medians also need read-only access to the input and
private scratch storage. Neither patch is part of the downloads.

The session's initialized DLL can export the
following constant arrays with default visibility.

| Entry point | Registration type | Opt-in table |
| --- | --- | --- |
| `.Call` | `R_CallMethodDef` | `R_ThreadSharedMethods_v1` |
| `.External` | `R_ExternalMethodDef` | `R_ThreadSharedExternalMethods_v1` |
| `.External2` | `R_ExternalMethodDef` | `R_ThreadSharedExternal2Methods_v1` |

Each entry must match the normal registration by name, address and
arity. End each table with `{NULL, NULL, 0}`. Calls by name and by
registration handle use the same lookup rules. The session pins the DLL from authorization until the job's
result or cancellation is published. The package author certifies
that the routine and its dependencies are reentrant in the same DLL.
The following operations have direct coverage in the public API tests.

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
  `Rf_setAttrib` and the `SET_*_ELT` setters only to write private output
  vectors. Stock extensions can also read through the typed pointers,
  for example `const double *p = REAL(x)`. A pointer to a shared argument
  is read-only even if the C type lacks `const`. R cannot intercept
  writes through an existing C pointer.
* A package may pass the original names vector or an ordinary attribute
  straight back to `Rf_setAttrib`. Reusing the exact pointer leaves the
  attribute in place. A different pointer, even to an equal value,
  would replace it. Some setters have additional effects. For example,
  assigning dimensions can remove dimnames. Make a private copy before
  using those setters.
* Use `R_getVar`, `R_getVarEx` and `R_existsVarInFrame` for lookups.
  Use `Rf_defineVar`, `Rf_setVar` and `R_removeVarFromFrame` to change
  bindings. `R_GetBindingType`, `R_ActiveBindingFunction` and the delayed
  and forced expression accessors inspect bindings without evaluating
  them. A shared assignment publishes the whole value, including
  its attributes and nested objects. Finish writing it before the call.
* Pass a symbol to `Rf_GetOption1` to read an option. Treat values
  borrowed from the session as read-only.
* `Rf_isNumeric`, `Rf_coerceVector` to double on numeric vectors and
  `SHALLOW_DUPLICATE_ATTRIB` from one vector to a private vector support
  vectorized math. Coercion may return the original, read-only input.
* `Rf_error`, `Rf_errorcall`, `Rf_warning`, `Rf_warningcall` and
  `Rf_warningcall_immediate` run worker condition handlers. For an
  unhandled warning, a negative `warn` suppresses it and `warn >= 2`
  converts it to an error. Otherwise the session delivers the warning
  as workers return results in a parallel map or when it first calls
  `wait()` on a future. This includes immediate warnings. `R_CheckUserInterrupt`
  checks cancellation and allows the session to park this worker.
  `R_CheckStack` and `R_CheckStack2` use the current worker's stack bounds.
* The constants `R_NilValue` and `NA_INTEGER` have session identity.
  External routines can traverse the evaluated argument list with
  `CAR` and `CDR`. The first element identifies the routine.
  Construct calls and pairlists with `Rf_cons`, `Rf_lang3` and
  `Rf_allocList`. Use `SET_TAG`, `SETCAR`, `SETCDR` and `SETCADR`
  through `SETCAD4R` on private cells. Updating a shared pairlist or
  external pointer takes exclusive access. A private head can still
  have a shared tail.
* `Rf_eval` re-enters the calling interpreter. `R_tryCatchError`,
  `R_withCallingErrorHandler`, `R_tryEval` and `R_tryEvalSilent` use its
  handler stack. `R_ParseVector` needs exclusive access to the parser.
  `Rprintf` and `REprintf` use the session's console and sinks.
* `R_PreserveObject` and `R_ReleaseObject` can protect a private value
  across collection. Outstanding references transfer to the session
  when the worker publishes a value or returns from an ordinary native
  call on the host. `R_Calloc` storage belongs to its
  caller until `R_Free`. Registering a finalizer requires exclusive access.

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
The registered generators use the invocation's stream. This includes normal, uniform, Poisson, binomial,
gamma and multinomial draws. `GetRNGstate`, `unif_rand`, `norm_rand` and
`PutRNGstate` use that stream. See
[the registration table](../src/library/stats/src/init.c).

Calls to `solve`, `svd`, `eigen`, `chol` and LAPACK QR use the
session's [bundled module](../src/modules/lapack/Lapack.c). The session
loads it on demand and verifies the module's worker dispatch table.
An active job pins the DLL through publication. Applying Q copies the
factorization during concurrent evaluation to protect shared reflectors.
These tests used the bundled BLAS and LAPACK. Check reentrancy and
thread counts separately when linking other implementations.

Audit the entire call tree. Never write through borrowed pointers,
share private R objects through a DLL global or rely on mutable exported
globals being thread-local. A pthread created by a package has no R
interpreter. Cancellation can leave a native routine directly.

See the [stock-built fixture](../tests/native-thread/fixtures/nativecompat/src/compat.c),
[concurrent calls](../tests/native-thread/concurrent-native.R) and
[option reader](../tests/native-thread/integration/option/workeroption.c).

### Event notification

A host running an event loop watches `thread_event_fd()` and calls
`thread_poll()` on readability. A job may need the session to answer
a request or publish a result before its own descriptor becomes readable.

`thread_event_fd(job)` stays readable after completion, including failure
and cancellation. Keep the future alive and let R manage the descriptor.
For many futures use `events <- thread_events()`, register each with
`events$add(job, data)` and watch `events$fd`. Call `events$poll()` in the
session to retrieve and remove completed registrations. `events$pending()`
counts distinct futures still registered. Never read or close a borrowed
descriptor yourself.

When the session calls an unaudited native routine directly, it pauses
readers. Workers can run during a blocking `wait()`, `wait_any()` or
`mtlapply()` in a callback. They pause again before R invokes a handler
or returns to native code. If the session runs the routine on behalf of
a worker, the callback can only read completed results.

A cooperating host can use `R_ThreadWait_v1` for a blocking
system call that cannot touch R data. See the
[Shiny and Plumber integrations](../tests/native-thread/integration/README.md).

## Inspect a run

Compare `thread_info()` before and after a map with no other work
outstanding. The change in `requests` counts operations involving
session data. The change in `session_requests` counts the subset
actually sent to the session. Ordinary reads are in the first count.
Loading a function or installing a symbol for the first time can
increase both. New strings are interned by workers.

`thread_info(job)[["timed_requests"]]` counts the requests measured by
`request_seconds`. The dispatcher handles the first request. A later
binding read can skip the timer if the worker holds read permission
or can get it immediately. The lookup still counts toward `requests`.
A timed request can finish on the worker.

`thread_info(job)` also reports worker identity, collections and
peak local heap size. See `?background`
for the [full counter definitions](../src/library/base/man/background.Rd) and the
[test guide](../tests/native-thread/README.md) for reproducible checks.
