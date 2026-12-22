# Native threads in R 4.6.2

This experimental fork runs R code on several native threads in one
process. It adds two ways to start work. Use `mtlapply()` for independent
calls and `background()` for a future you can collect later.

[Downloads and examples](https://t-kalinowski.github.io/r-source/) ·
[Implementation](../PROJECT.md) ·
[Validation](native-thread-validation.md) ·
[Package comparison](../tests/native-thread/compatibility/README.md)

## Build

Use Linux with glibc, GNU make, binutils (including `objcopy`) and the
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
order and names. Before processing any inputs, the caller evaluates
all supplied arguments in `...` once in call order. This includes
unused arguments, even at width one or with empty input. An argument
can call `wait()`. If it raises an error, the map never starts.

The default width is two. Set `options(threads = n)` with `n` from 1
through 8 to limit concurrent work. Reducing the limit affects dispatch.
It leaves active jobs and existing threads alone. At width one and for
empty input, `mtlapply()` uses the ordinary `lapply()` evaluator in the
calling session. At width one `background()` still runs on a worker.

### Choosing a worker count

Try widths one through the number of physical cores available to R.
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

Submit work from the session. A worker can wait for an earlier running
job or read a published result. The wait holds a worker slot. Waiting
for a queued job, itself or a job that started later would risk a
deadlock and raises an error. Prefer `then()` for a single dependency.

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
Use `file.path()` to join strings. Change the working directory in
the session. See [native calls and shared state](native-thread-effects.md)
for examples with closures, computed names and the C API.

### Random numbers

Seed each parallel invocation before drawing. The stream belongs to
the invocation and does not carry over to the next input on that worker.
Seeding from the input index gives the same result across schedules.

```r
minutes <- faithful$waiting
resample <- function(i) {
    set.seed(i)
    mean(sample(minutes, replace = TRUE))
}
means <- mtlapply(1:200, resample)
stopifnot(identical(means, lapply(1:200, resample)))
```

Workers support Mersenne-Twister and L'Ecuyer-CMRG with the default
normal and sample kinds. Explicit integer seeds are convenient for
examples. They provide no guarantee of disjoint streams. Width one
uses the session's RNG. See the [proposal for automatic streams](native-thread-rng.md)
for a possible extension.

## Worker limits

Workers support a subset of base R, including closures, bytecode,
condition handlers, lists, matrices, data frames and selected S3
methods. They support private active and delayed bindings. A worker
cannot run a shared active binding or force an arbitrary unforced
promise in a shared environment. Supported shared ALTREP objects
include compact sequences, deferred numeric strings and base attribute
wrappers over supported storage.

Load packages before submitting work. The session can fetch lazy
bindings in a loaded namespace. A package that runs in the session can
still fail on a worker. Native routines require explicit review and
registration. A worker error can follow a visible side effect, so the
runtime never automatically retries the call in the session.

Use a fresh process for experiments. Live custom connections and
custom-allocated vectors prevent submission. The pool cannot be reused
after a fork. Some native calls and garbage collections pause workers.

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
  `Rf_setAttrib` and the `SET_*_ELT` setters only to write private output
  vectors. Stock extensions can also read through the typed pointers,
  for example `const double *p = REAL(x)`. A pointer to a shared argument
  is read-only even if the C type lacks `const`. R cannot intercept
  writes through an existing C pointer.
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

Calls to `solve`, `svd`, `eigen`, `chol` and LAPACK QR use the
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

See the [stock-built fixture](../tests/native-thread/fixtures/nativecompat/src/compat.c)
and [option reader](../tests/native-thread/integration/option/workeroption.c).
The fork dispatches supported public C functions to the interpreter that
entered the routine. A thread created by a package has no such interpreter.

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

The session pauses readers around unaudited native callbacks. Workers
can run during a blocking `wait()`, `wait_any()` or `mtlapply()` in a
callback. They pause again before R invokes a handler or returns to
native code. A cooperating host can use `R_ThreadWait_v1` for a blocking
system call that cannot touch R data. See the
[Shiny and Plumber integrations](../tests/native-thread/integration/README.md).

## Inspect a run

Compare `thread_info()` before and after a map with no other work
outstanding. The change in `requests` counts operations involving
session data. The change in `session_requests` counts the subset
actually sent to the session. Ordinary reads are in the first count.
Loading a function or installing a symbol for the first time can
increase both. New strings are interned by workers.

`thread_info(job)` also reports worker identity, private collections,
peak heap size and storage adopted by the session. See `?background`
for the [full counter definitions](../src/library/base/man/background.Rd) and the
[test guide](../tests/native-thread/README.md) for reproducible checks.
