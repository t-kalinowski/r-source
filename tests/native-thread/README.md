# Native thread regression tests and benchmarks

These tests exercise the experimental Linux/glibc backend. They deliberately
test supported semantics and rejection boundaries, including raw native writes,
GC torture, bytecode transfer, cancellation, signals, and origin-lease lifetime.
They do not establish thread safety for arbitrary packages or native callbacks.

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
through `/proc` and `select()`.

If `digest`, `jsonlite`, and `data.table` are available in `R_LIBS`, the runner
also checks serial use of them. To reproduce the binary-compatibility test,
compile/install those packages using pristine R, then run the candidate against
that unchanged library. The report identifies the tested versions.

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
| `startup.R` | Exercise eight simultaneous workers via both launchers without user-supplied tunables. |
| `thread-core.R` | Ordinary expressions, closures, control flow, local mutation, dependencies, overlapping allocation/GC, and errors. |
| `lapply-compat.R` | Ordering, names, dots, laziness, empty inputs and NULL results. |
| `map.R` | Serial effects without pool creation, uneven parallel batches, names, errors and recovery. |
| `methods.R` | Base S3 method dispatch, value classes, local evaluation and registry isolation. |
| `stats.R` | Interpreted and compiled stats calls, routine identity, arity and native rejections. |
| `bridge-semantics.R` | Operator rebinding, function lookup, promises, aliases/cycles, environment attributes, bytecode, restrictions. |
| `shared-payload.R` | Large input/result payload borrowing, metadata counters, and independent copy-on-modify. |
| `compact.R` | Constant-size transfer of unexpanded integer and double sequences. |
| `detached.R` | Snapshot submission from a native callback and progress alongside unrelated work. |
| `events.R` | Independent per-future completion, cancellation, late subscriptions and descriptor lifetime. |
| `gc-torture.R` | Frequent main/worker collection around compiled evaluation, captures and results. |
| `threadpolicy.R` | Main raw-pointer mutation, native callback reentry and error unwinding. |
| `custom-resource-gates.R` | Custom allocator/connection lifetime restrictions, NULL/error rollback, and recovery after release. |
| `retained-snapshot.R` | A completed result remains a snapshot after native mutation of its input. |
| `lifecycle.py` / `lifecycle.R` | Environment preservation, cancellation, dependency lifetime, shutdown, SIGINT, notification FD and fork rejection. |
| `nativecompat.R` | Unchanged native binary allocation/protection/evaluation/error fixture. |
| `packages.R` | Representative unchanged CRAN binaries in serial evaluation. |

## Measurement

Run `baseline.R` once with each executable, with no concurrent compilation or
other benchmark. It warms each workload and records seven raw repetitions.
Use `summarize.py` to compare logs. Reverse process order or repeat pairs when a
result is close to noise or a regression needs checking.

Run the parallel benchmark as:

```sh
/path/to/candidate/bin/Rscript --vanilla \
  tests/native-thread/parallel-benchmark.R
```

It reports warmed one/two/four/eight-worker evaluation, main `lapply` with its
default JIT, pool-growth cost, 200-tiny-task batches, and process RSS. Worker JIT
is disabled, but already compiled functions now retain their bytecode. Never
compare interpreted-worker timing with compiled serial timing without stating
that distinction. RSS includes retained loader instances and allocator caches.
The report records the exact tested configuration and measured limitations.

`evidence/` contains the measured outputs used by the implementation report.
These are observations from one development host, not CI performance gates.

## Not established

No Windows/macOS backend, full CRAN validation, Shiny/IDE integration, long-run
production soak, or ASan/TSan run is included. Native worker calls,
dynamic environment discovery and class dispatch remain restricted. Adding an
operation to the worker allowlist requires reviewing its effects and tests.
