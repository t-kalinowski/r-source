# Native thread regression tests and benchmarks

These tests exercise the experimental Linux/glibc backend. They deliberately
test supported semantics and rejection boundaries, including raw native writes,
GC torture, bytecode execution, cancellation, signals and result lifetime.
They do not establish thread safety for arbitrary packages or native callbacks.

The [200-package comparison](compatibility/README.md) runs separately
against the [distribution build](../../tools/native-threads/README.md).
It uses stock R package binaries and compares results with the fork
before, during and after a job, and on a worker.

The [package examples](integration/packages/README.md) show how to opt
individual native routines into workers. They build patched copies
of rlang and matrixStats with stock R in a temporary library.

## Build and run

Build the candidate and an unmodified checkout of the same R release.
Use matching compilers and configure options for performance and ABI comparisons.
The [build instructions](../../doc/native-threads.md#build) cover the minimal
configuration. Run the tests from the repository root.

```sh
tests/native-thread/run.sh \
  /absolute/path/r-thread-build/bin/R \
  /absolute/path/r-upstream-build/bin/R
```

The script builds two small native fixtures **with pristine R**, then loads the
same binaries in the candidate. It uses a temporary package library, bounded
subprocess timeouts, and the normal GNU/Linux launchers. Logs go to `results/` by default.
The lifecycle driver sends SIGINT only to its own subprocess and kills its own
process group on timeout. Its notification test observes the completion pipe
through `/proc` and `select()`. In `live_select` it waits for the future's
eventfd to become readable before interrupting the sleeping session.

If `digest`, `jsonlite`, and `data.table` are available in `R_LIBS`, the runner
also checks serial use of them. To reproduce the binary-compatibility test,
compile/install those packages using pristine R, then run the candidate against
that unchanged library. The report identifies the tested versions.

Compare the exported C ABI symbol names and types with:

```sh
python3 tests/native-thread/compare-symbols.py \
  /path/to/upstream/lib/libR.so /path/to/candidate/lib/libR.so
```

This check does not establish binary compatibility of layouts or behavior.

For upstream's full suite after a minimal no-LaTeX build, run from each build
directory:

```sh
make -j4 -C src/library docs
make -C doc NEWS.rds NEWS.2.rds NEWS.3.rds
make -j4 check
```

## ThreadSanitizer

For the tested Ubuntu GCC 13.3.0 and `libtsan2` 14.2.0 on Linux x86-64,
use a fresh build directory so every C object receives
`-U_FORTIFY_SOURCE`. This Ubuntu compiler enables
`_FORTIFY_SOURCE=3` implicitly. This redirects nonlocal jumps to
`__longjmp_chk`, which the installed ThreadSanitizer runtime does not
intercept. Repeated jumps fill its recorded function stack and can crash
in `__tsan::FuncEntry`, including during a build or serial R evaluation.
The [continuation investigation](evidence/2026-12-26-tsan-chain/README.md)
includes standalone reproductions and debugger traces.

```sh
thread_source=$PWD
mkdir /tmp/r-thread-tsan
cd /tmp/r-thread-tsan
setarch x86_64 -R "$thread_source/configure" \
  --enable-R-shlib --with-x=no --without-recommended-packages \
  --with-readline=no --with-tcltk=no --without-aqua --disable-java \
  CPPFLAGS=-U_FORTIFY_SOURCE \
  CFLAGS='-O1 -g -fno-omit-frame-pointer -fsanitize=thread' \
  FFLAGS='-O1 -g -fno-omit-frame-pointer -fsanitize=thread' \
  CXXFLAGS='-O1 -g -fno-omit-frame-pointer -fsanitize=thread' \
  LDFLAGS=-fsanitize=thread
TSAN_OPTIONS=halt_on_error=1:history_size=7 setarch x86_64 -R make -j6
TSAN_OPTIONS=halt_on_error=1:history_size=7 setarch x86_64 -R \
  bin/Rscript --vanilla "$thread_source/tests/native-thread/nested-depth.R"
```

## Coverage

| File | Purpose |
| --- | --- |
| `live-lookup.R`, `live-access.R`, `live-strings.R` | Direct lexical lookup, replacement callbacks, captured loop indices, interning and concurrent string reads. |
| `live-ownership.R`, `live-publication.R`, `live-concurrent.R` | Private allocation, retirement of a job's allocations, reclamation of dead temporaries, JIT and worker reuse. |
| `shared-heap.R`, `shared-pages.R` | Whole-heap accounting, local collection, reuse of slots beside earlier results and reuse of vector storage across types. |
| `live-bindings.R`, `live-rebinding.R` | Shared assignment and removal, escaping closures, aliases, concurrent writers, hash growth and collection after rebinding. |
| `live-options.R` | Session option access from R and C, previous values and validation errors. |
| `live-roots.R` | Reclamation of expired lookups, closure capture and list elements detached by native code. |
| `live-generations.R` | Joint tracing before and after native writes, young and full collections, removed bindings during a worker map and rebinding during an `mget()` callback. |
| `live-gc.R` | Worker collections, shared peaks, finalizers waiting for another future and allocation torture. |
| `live-pressure.R` | Collection while a worker is still running, older garbage, failed shared writes, retrying exclusive access and preservation of random streams. |
| `live-environments.R` | Dynamic lookup, active and delayed bindings, locks, private frame changes, `ls()`, `objects()`, grouped `mget()`, `eapply()` and `as.list()` on environments. |
| `live-idle.R` | Direct lookups while a stock-built host blocks in `poll()`, a worker in `wait_any()`, joint GC at reply and publication, continuation events and enclosing native scopes. |
| `live-host-events.R` | A blocking host watches the pool and an event set, wakes on a late subscription and reuses the set across three batches. |
| `live-completion.R` | FIFO publication, cancelled calls, deferred handoffs and pending answers that fit separately but exceed the vector limit together. |
| `live-bytecode.R` | Direct opcode execution, compiled arithmetic, stack roots and operator restrictions. |
| `live-bytecode-replacement.R` | Local and enclosing assignments, nested replacements and shared call constants. |
| `live-messages.R` | Direct failures through the base message builder, dots, `lapply` and type names. |
| `live-dependencies.R` | One-worker continuations, cycles through result environments, shared identity, cancellation and error propagation. |
| `live-wait.R` | Direct workers in `wait()` and `wait_any()`, completion order, event counts across a wait, handle lifetime during a host callback or worker suspension, cancellation and cycles with another ready input. |
| `nested-futures.R` | Worker submissions, captured frames that outlive or overlap their callers, continuations and random streams. |
| `nested-wait.R`, `nested-conditions.R` | Waiting on children, cancellation of circular waits, condition identity, warning delivery and independent cancellation on the same or another worker. |
| `nested-pool.R` | Collection with every worker running a child, including native callbacks and promotion to the session heap. |
| `nested-depth.R` | Chains of 4,096 independent waits and continuations at width one, interpreted and compiled. |
| `nested-stacks.R` | Native callback waits, `Cstack_info()` across a wait, interrupt polls, collection while parked, last-error state, cancellation and recovery from C and protection stack overflows at `--max-ppsize=30000` and `90000`. |
| `live-expressions.R` | Live reads before and during execution, expression frames and returned closures. |
| `live-map.R`, `live-calls.R` | Direct result storage, private answers across GC, parallel and recursive maps, lazy map arguments, nested waits and host collection, missing arguments, private frames and dynamic calls. |
| `shared-promises.R` | Grouped reads, requests from child futures and parallel inputs, nested session waits, nonlocal exits and retries of published promises. |
| `nested-map.R` | Worker maps, caller random streams, sibling readers, forwarding arguments across frame publication, typed errors and cancellation. |
| `live-handlers.R`, `live-warnings.R`, `live-classes.R` | Local handlers, exit actions, typed conditions, restarts and ordered warning delivery. |
| `live-s3.R`, `live-references.R` | S3 dispatch and inheritance, mutable reference attributes and environment enumeration. |
| `live-dll.R`, `live-lazy.R`, `live-packages.R` | Registered native routines, DLL lifetime, lazy loading and preinstalled CRAN packages on the session heap. |
| `live-boundaries.R`, `live-native.R`, `live-conditions.R`, `live-pool.R` | Direct task limits, native pauses, errors and pool capacity. |
| `startup.R`, `width.R` | Launchers, eight workers and configured pool width. |
| `thread-core.R`, `scheduler.R`, `live-dependencies.R`, `completion.R` | Concurrent R evaluation, dependency graphs, errors and completion ordering. |
| `visibility.R`, `warnings.R`, `conditions.R` | Result visibility, reentrant warning delivery and typed errors. |
| `live-matching.R` | Positional and named matching, missing defaults, worker handlers and unused-argument errors through forwarded dots. |
| `lapply-compat.R`, `map.R` | Serial and parallel mapping, alias identity, names, dots, duplicate readers, active bindings, dependency lifetime, nested warning handlers and cleanup on exit. |
| `jit.R` | First-call compilation of background functions, loops and maps, including disabled JIT and lazy bindings. |
| `lookups.R` | Literal lexical lookups, function lookup past data, explicit environments, promises and masked operators. |
| `dots.R` | Enclosing variadic arguments in expressions, maps and returned closures. |
| `methods.R`, `s3-lookup.R`, `stats.R`, `models.R`, `regression.R` | Lexical S3 dispatch, local package methods, distributions, LAPACK and formula-based model evaluation. |
| `utils.R` | Lazy package bindings, local promises that shadow exports, S3 methods and file access limits. |
| `reductions.R` | Comparisons, cumulative functions and covariance, with per-evaluator storage checks. |
| `optimization.R` | Objective, gradient, root and integration callbacks, GC, error propagation and explicit seeds. |
| `glm.R` | Binomial and Poisson fits, summaries, predictions, family callbacks and shared vector reads. |
| `radix.R` | Read-only radix keys, secondary keys with tie groups, missing values and character tables. |
| `grouping.R` | Group permutations and boundaries, rounding, character groups and transfer of the result class. |
| `tables.R` | Summaries, frequency tables, factor bins, cross-tabulations, read-only tabulation and warning conversion without changing the session's policy. |
| `lazy-list.R`, `shared-payload.R`, `compact.R` | Lazy values, aliases, ownership and large-vector sharing. |
| `scalar-lists.R`, `queued.R` | Scalar storage modes, queued inputs and lifetime. |
| `threadpolicy.R`, `policy.R` | Native mutation barriers and worker primitive limits. |
| `native-workers.R`, `exports.R` | Stock-built opt-in native routines, C condition APIs and package exports. |
| `legacy-native.R`, `concurrent-native.R`, `native-dots.R` | Unmodified DLLs, short host calls, preserved objects shared through C storage, simultaneous C API calls, and promise metadata before and after forcing. |
| `events.R`, `event-sets.R`, `event-load.R` | Completion notifications, duplicate subscriptions, cancellation and collection of abandoned sets. |
| `lifecycle.py`, `lifecycle.R`, `quit-cancel.R` | Recovery after node and vector limit errors, cancelled interactive quits, errors in `.Last`, shutdown with parked readers or while the session evaluates a map argument for a promoted worker or host callback, SIGINT, notifications and fork rejection. |
| `gc-torture.R`, `custom-resource-gates.R` | GC, custom native resources and input/result lifetime. |
| `packages.R`, `library.R` | Existing package binaries and a loaded package library during work. |

Exercise the string test under Helgrind too. Concurrent writes to the
encoding flags need not change the answer in R. Use short scheduling
quanta so both threads run during the interning loop.

```sh
R -d "valgrind --tool=helgrind --fair-sched=yes --scheduling-quantum=1000 --error-exitcode=42" \
  --vanilla --slave -f tests/native-thread/live-strings.R
```

## Map argument requests

The map caller owns each supplied promise while the map is active.
The tests use closures and shared environments to let a child or a
sibling input reach the promise first. One case makes the session
wait for a worker's argument while that worker waits for a different
argument from the session. Both callers must be able to evaluate an
independent request during a wait.

Each outstanding request keeps its promise and reply in the shared
root set. A reply can arrive while the requester is evaluating another
argument. The queue releases the record once both sides have finished.
Cancellation before evaluation leaves the argument lazy. If the map
returns first, an independent child can still evaluate its captured
promise under the ordinary shared binding rules.

For duplicate readers, both session and worker callers follow promise
wrappers, local names and positions in `...`. Two different names
can lead to one pending promise through several forwarding calls.
So can two uses of `..2`, without evaluating `..1`. A caller checks
each binding again after suspension because it may have changed.
The check skips active bindings and enclosing environments. It does
not evaluate expressions to predict dependencies. Other shared
promises can require exclusive access.

A worker with exclusive access or in a callback on the session cannot
wait for an unresolved future. Status checks can serve an argument
request but do not release a slot for queued work. Circular waits
still require cancellation.

## Measurement

The [runtime redesign report](evidence/runtime-redesign/README.md)
compares individual calls, bursts and sustained work with automatic
collection. The [benchmark guide](map-benchmark.md) covers maps,
future round trips and shared writes.

The [shared heap study](evidence/2026-12-23-af6c8ed70b/README.md)
compares stock R with one to five workers, tracks page and vector
reuse and measures automatic collections with no explicit calls to
`gc()`. The [validation report](evidence/2026-12-23-af6c8ed70b/validation.md)
covers unmodified packages and the Ubuntu installer.

For the shared heap, run the following on an otherwise idle Linux host.

```sh
python3 tests/native-thread/run-shared.py \
  /path/to/upstream/bin/Rscript /path/to/candidate/bin/Rscript /tmp/r-shared
```

Each width runs in a fresh process. Width zero uses pristine `lapply`.
At width one `mtlapply` uses its ordinary serial path and `background`
uses one worker. Each CSV contains five samples in milliseconds per
batch. Divide by `units` for the cost per call, map or transfer.
The parameter and free-variable loops each run 60 calls of 131,072
additions. The allocation case builds and indexes 983,040 lists.
The tiny case runs 40 maps of 200 items. JIT is off and the same
functions are explicitly compiled on both builds.

For individual futures the script checks worker bytecode and records
the median first timed request in microseconds and total dispatch and
local GC time across jobs. For complete batches, `worker_pages` counts
new small-object pages. Submission and retrieval overlap, so neither
partial measurement reports that count. A direct binding read
counts toward `requests` and skips the timer if the worker holds
permission or can regain it immediately. `timed_requests` counts the
operations covered by `request_ms`. Worker times can overlap.
The GC case holds a reader on each worker across a native call and a full
collection. Peak RSS is the process high-water mark up to that sample.
The final transfer cases borrow a 32 MB vector 100 times and produce
one new vector of the same size.

For the fixed-work compiled loop, run `Rscript --vanilla
tests/native-thread/direct-benchmark.R 0` on both builds. Repeat with
widths 1 through 5 on the candidate. Each CSV row averages five batches
of 60 jobs. The script checks each answer and the worker evaluator
used, outside the timed region.

Run the serial comparison with no concurrent compilation or other benchmark:

```sh
python3 tests/native-thread/run-serial-comparison.py \
  /path/to/upstream/bin/Rscript /path/to/candidate/bin/Rscript \
  --output /tmp/r-serial
```

The runner warms five ordinary R workloads and records two seven-sample
batches per build in upstream/candidate/candidate/upstream order.
Add `--idle-workers 4` to include two more candidate processes in the
middle. Each starts a direct job on every worker, waits for them all
and checks that the pool is idle before beginning the same serial work.
The runner checks results against stock R across all modes.

The [serial profile](evidence/2026-12-22-0a1e91c538/README.md) compares
stock R with the fork before and after the interpreter and allocator changes.
It links the raw elapsed times, native samples and instruction counts.
Use the [Callgrind instructions](evidence/2026-12-22-c6c8fefdf3/serial-profile/README.md#repeat-the-instruction-profile)
to measure one warmed workload with `baseline.R --callgrind`.

To profile the homepage bootstrap, run
`Rscript --vanilla tests/native-thread/bootstrap-benchmark.R 5 7` for seven
timed maps at five workers. Repeat with 0 for `lapply` and with 1 through
4 for `mtlapply`. The script checks each result against serial R.
It also times the component operations separately. Compare
`session_requests` with `requests` to see how many operations, such as
looking up a function or following an enclosing environment, went to the
session. Run in a fresh process with no unrelated jobs.

To see what happens before the session has dispatched `mean()`, run
`Rscript --vanilla tests/native-thread/bootstrap-first.R 5`. It measures
the first map and five repeats, runs the same code with `lapply()`, then
measures five more maps. All eleven results must match the serial one.
Run each width in a fresh process. Width one uses the serial evaluator,
so this check needs at least two workers.

To vary the work per replicate, run
`Rscript --vanilla tests/native-thread/bootstrap-scaling.R 1 scaling1.csv`.
It holds the map at 200 means and repeats the 272 waiting times 1, 4, 16
and 64 times. A separate map takes 2,000 samples of the original size.
Each size runs with `lapply()` and 1 through 5 threads. The first
argument identifies the run. Even runs reverse the order of worker counts.

`evidence/` contains the measured outputs used by the implementation report.
These are observations from one development host, not CI performance gates.
The [integration guide](integration/README.md) covers the Shiny and Plumber
forks, real HTTP checks and RStudio/Positron embedding probes.

## Not established

No Windows/macOS backend, full CRAN validation or long-run production soak is
included. The [worker limits](../../doc/native-threads.md) describe current
restrictions on code that mutates the session or enters a native library. Adding an operation to the worker allowlist requires reviewing its
effects and tests.
