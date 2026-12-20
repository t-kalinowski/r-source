# Native thread regression tests and benchmarks

These tests exercise the experimental Linux/glibc backend. They deliberately
test supported semantics and rejection boundaries, including raw native writes,
GC torture, bytecode transfer, cancellation, signals, and origin-lease lifetime.
They do not establish thread safety for arbitrary packages or native callbacks.

The [200-package comparison](compatibility/README.md) runs separately
against the [distribution build](../../tools/native-threads/README.md).
It uses stock R package binaries and compares results with the fork
before, during and after a job, and on a direct worker.

The [package examples](integration/packages/README.md) show how to opt
individual native routines into direct workers. They build patched copies
of rlang and matrixStats with stock R in a temporary library.

## Build and run

Build the candidate and an unmodified checkout of the same R release. Both must
use the same configure/compiler options and `--enable-R-shlib`. See
`../../doc/native-threads.md` for a minimal build. Then run:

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

Expressions and parallel maps use the shared heap by default. The
runner also exercises the isolated evaluator with `threads.direct = FALSE`.
To run a snapshot case independently, start a fresh session and use
`options(threads.direct = FALSE)` before sourcing its script. The runner
repeats 26 scripts with direct evaluation enabled and checks
that no isolated worker was started.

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

## Coverage

| File | Purpose |
| --- | --- |
| `live-lookup.R`, `live-access.R`, `live-strings.R` | Direct lexical lookup, replacement callbacks, captured loop indices, interning and concurrent string reads. |
| `live-ownership.R`, `live-publication.R`, `live-concurrent.R` | Private allocation, transfer, JIT and worker reuse. |
| `live-bindings.R`, `live-rebinding.R` | Shared assignment and removal, escaping closures, aliases, concurrent writers, hash growth and collection after rebinding. |
| `live-options.R` | Session option access from R and C, previous values and validation errors. |
| `live-roots.R` | Reclamation of expired lookups, closure capture and list elements detached by native code. |
| `live-generations.R` | Young session collections, promotion, joint tracing after native writes, removed bindings during a worker map and rebinding during an `mget()` callback. |
| `live-environments.R` | Dynamic lookup, active and delayed bindings, locks, private frame changes, `ls()`, `objects()`, grouped `mget()`, `eapply()` and `as.list()` on environments. |
| `live-idle.R` | Direct lookups while a stock-built host blocks in `poll()`, a worker in `wait_any()`, joint GC at reply and publication, continuation events and enclosing native scopes. |
| `live-host-events.R` | A blocking host watches the pool and an event set, wakes on a late subscription and reuses the set across three batches. |
| `live-completion.R` | FIFO publication, cancelled calls and readiness while the session defers handoffs. |
| `live-bytecode.R` | Direct opcode execution, compiled arithmetic, stack roots and operator restrictions. |
| `live-bytecode-replacement.R` | Local and enclosing assignments, nested replacements and shared call constants. |
| `live-messages.R` | Direct failures through the base message builder, dots, `lapply` and type names. |
| `live-dependencies.R` | One-worker continuations, cycles through result environments, shared identity, cancellation and error propagation. |
| `live-wait.R` | Direct workers in `wait()` and `wait_any()`, completion order, event counts across a wait, handle lifetime during a host callback or worker suspension, cancellation and cycle rejection. |
| `live-expressions.R` | Live reads before and during execution, expression frames and returned closures. |
| `live-map.R`, `live-calls.R` | Parallel and recursive maps, computed list elements across GC, lazy arguments during nested waits and host collection, missing arguments, private frames and dynamic calls. |
| `live-handlers.R`, `live-warnings.R`, `live-classes.R` | Local handlers, exit actions, typed conditions, restarts and ordered warning delivery. |
| `live-s3.R`, `live-references.R` | S3 dispatch and inheritance, mutable reference attributes and environment enumeration. |
| `live-dll.R`, `live-lazy.R`, `live-packages.R` | Registered native routines, DLL lifetime, lazy loading and preinstalled CRAN packages on the session heap. |
| `live-boundaries.R`, `live-native.R`, `live-conditions.R`, `live-pool.R` | Direct task limits, native pauses, errors and pool capacity. |
| `startup.R`, `capacity.R`, `width.R` | Launchers, eight workers and configured pool width. |
| `thread-core.R`, `scheduler.R`, `dependencies.R`, `completion.R` | Concurrent R evaluation, dependency graphs, errors and completion ordering. |
| `visibility.R`, `warnings.R`, `conditions.R` | Result visibility, reentrant warning delivery and typed errors. |
| `lapply-compat.R`, `map.R`, `map-capture.R` | Serial and parallel mapping, single capture, alias identity, names, dots, dependency lifetime, nested warning handlers and cleanup on exit. |
| `jit.R` | First-call compilation of background functions, loops and maps, including disabled JIT and lazy bindings. |
| `lookups.R` | Literal lexical lookups, function lookup past data, explicit environments, promises and masked operators. |
| `dots.R` | Enclosing variadic arguments in expressions, maps and returned closures. |
| `methods.R`, `s3-lookup.R`, `stats.R`, `models.R`, `regression.R` | Lexical S3 dispatch, local package methods, distributions, LAPACK and formula-based model evaluation. |
| `utils.R` | Lazy package bindings, local promises that shadow exports, S3 methods and file access limits on both paths. |
| `reductions.R` | Comparisons, cumulative functions and covariance, with per-evaluator storage checks. |
| `optimization.R` | Objective, gradient, root and integration callbacks, GC, error propagation and explicit seeds. |
| `glm.R` | Binomial and Poisson fits, summaries, predictions, family callbacks and shared vector reads. |
| `radix.R` | Read-only radix keys, secondary keys with tie groups, missing values and character tables. |
| `grouping.R` | Group permutations and boundaries, rounding, character groups and transfer of the result class. |
| `tables.R` | Summaries, frequency tables, factor bins, cross-tabulations, read-only tabulation and warning conversion without changing the session's policy. |
| `bridge-semantics.R`, `lazy-list.R`, `shared-payload.R`, `compact.R` | Lexical capture, lazy values, aliases, ownership and large-vector sharing. |
| `metadata.R`, `scalar-lists.R`, `batch-results.R` | Snapshot size, graph growth, scalar storage modes, million-element maps and retention of worker batches. |
| `checkpoints.R`, `detached.R`, `threadpolicy.R`, `policy.R` | Active-reader checkpoints, native callback snapshots, pointer mutation barriers and worker primitive limits. |
| `native-workers.R`, `exports.R` | Stock-built opt-in native routines, C condition APIs and package exports. |
| `events.R`, `event-sets.R`, `event-load.R` | Direct and snapshot notifications, duplicate subscriptions, cancellation and collection of abandoned sets. |
| `lifecycle.py`, `lifecycle.R` | Shutdown with parked readers, SIGINT, notifications and fork rejection. |
| `gc-torture.R`, `custom-resource-gates.R`, `retained-snapshot.R` | GC, custom native resources and input/result lifetime. |
| `packages.R`, `package-exports.R`, `library.R` | Existing package binaries and a loaded package library during work. |

Exercise the string test under Helgrind too. Concurrent writes to the
encoding flags need not change the answer in R. Use short scheduling
quanta so both threads run during the interning loop.

```sh
R -d "valgrind --tool=helgrind --fair-sched=yes --scheduling-quantum=1000 --error-exitcode=42" \
  --vanilla --slave -f tests/native-thread/live-strings.R
```

## Measurement

For the shared heap, run the following on an otherwise idle Linux host.

```sh
python3 tests/native-thread/run-shared.py \
  /path/to/upstream/bin/Rscript /path/to/candidate/bin/Rscript /tmp/r-shared
```

Each width runs in a fresh process. Width zero uses pristine `lapply`.
At width one `mtlapply` uses its ordinary serial path and `background`
uses one worker. Each CSV contains five samples in milliseconds per
batch. Divide by `units` for the cost per call, map or transfer.
The parameter and free-variable loops each run 24 calls of 131,072
additions. The allocation case builds and indexes 393,216 lists.
The tiny case runs 40 maps of 200 items. JIT is off and the same
functions are explicitly compiled on both builds.

For individual futures the script checks worker bytecode and records
the median first request in microseconds, total request and private GC
time across jobs, and bytes adopted on return. Worker times can overlap.
The GC case holds a reader on each worker across a native call and a full
collection. Peak RSS is the process high-water mark up to that sample.
The final transfer cases borrow a 32 MB vector 100 times and produce
one new vector of the same size. The script rejects any snapshot worker.

For the fixed-work compiled loop, run `Rscript --vanilla
tests/native-thread/direct-benchmark.R 0` on both builds. Repeat with
widths 1, 2, 4 and 6 on the candidate. Each CSV row averages five batches
of twelve jobs. The script checks each answer and the worker evaluator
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

To profile the homepage bootstrap, run
`Rscript --vanilla tests/native-thread/bootstrap-benchmark.R 8 7` for seven
timed maps at eight workers. Repeat with 0 for `lapply` and with 1, 2, 4
and 6 for `mtlapply`. The script checks each result against serial R.
It also times the component operations separately. Compare
`session_requests` with `requests` to see how many operations, such as
looking up a function or following an enclosing environment, went to the
session. Run in a fresh process with no unrelated jobs.

To see what happens before the session has dispatched `mean()`, run
`Rscript --vanilla tests/native-thread/bootstrap-first.R 8`. It measures
the first map and five repeats, runs the same code with `lapply()`, then
measures five more maps. All eleven results must match the serial one.
Run each width in a fresh process. Width one uses the serial evaluator,
so this check needs at least two workers.

To vary the work per replicate, run
`Rscript --vanilla tests/native-thread/bootstrap-scaling.R 1 scaling1.csv`.
It holds the map at 200 means and repeats the 272 waiting times 1, 4, 16
and 64 times. A separate map takes 2,000 samples of the original size.
Each size runs with `lapply()` and 1, 2, 4, 6 and 8 threads. The first
argument identifies the run. Even runs reverse the order of worker counts.

Run the separate snapshot benchmark with fresh processes for each pool size.

```sh
tests/native-thread/run-parallel.sh \
  /path/to/candidate/bin/Rscript /path/to/upstream/bin/Rscript \
  /tmp/r-parallel
```

It reports five warmed samples at widths one, two, four, six and eight against
pristine `lapply`. It includes allocation, explicit collection, tiny maps,
startup, scheduling, transfer and RSS. Worker JIT is disabled, but compiled
functions retain bytecode. RSS includes retained loader instances and allocator
caches.

`lease-roots.R` checks that queued inputs and returned views stay live
across collections in their owners. It also checks the extra cons cells
used to pin thousands of distinct vectors. With the stock-built
`threadpolicy` fixture on the library path, run
`Rscript --vanilla tests/native-thread/lease-benchmark.R` to measure
capture, native-call detachment and release separately. The benchmark
holds the only worker busy to control when queued inputs are released.

Use `Rscript --vanilla tests/native-thread/storage-benchmark.R` on two
threaded builds to compare sparse character reads, the peak vector cells
used to restore small map slices, and the caller-owned payload bytes
retained after joining a map. The benchmark reports five samples after
warmup. On a 64-bit build a vector cell holds eight bytes. These counts
exclude C metadata and differ from process RSS.

`evidence/` contains the measured outputs used by the implementation report.
These are observations from one development host, not CI performance gates.
The [integration guide](integration/README.md) covers the Shiny and Plumber
forks, real HTTP checks and RStudio/Positron embedding probes.

## Not established

No Windows/macOS backend, full CRAN validation or long-run production soak is
included. Dynamic environment discovery and broad class dispatch remain
restricted. Adding an operation to the worker allowlist requires reviewing its
effects and tests.
