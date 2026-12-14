# Validation and measurements

Baseline: upstream R 4.6.2, Git commit `e85781e32cde2aa7021b921ee183972bd7988448`.
Both builds used GCC/GFortran 14.2.0 with the same configure flags and default `-g -O2`. Measurements were made in the same Linux container. Build and source fingerprints are in `../tests/native-thread/evidence/candidate-build.json`.

## Serial behavior and binary compatibility

- Pristine and candidate `make check` completed with exit status 0. Both emitted accepted environment-specific reference differences for documentation, plotting and Internet availability.
- Ordinary serial correctness checks passed.
- The original `nativecompat`, digest 0.6.39, jsonlite 2.0.0 and data.table 1.18.6.1 binaries, all built with pristine R, passed the candidate serial tests without recompilation.
- No exported upstream symbols disappeared or changed symbol type; the candidate adds 32 exported `R_thread_*` symbols. This symbol check and package sample do not establish complete ABI compatibility.

## Serial performance

Two seven-sample batches per build were run in upstream/candidate/candidate/upstream process order. Each workload was warmed before timing and GC ran before each sample. The table uses the median of all 14 samples per workload/build.

| Workload | Upstream, s | Candidate, s | Candidate / upstream |
| --- | ---: | ---: | ---: |
| arithmetic_loop | 0.3045 | 0.3325 | 1.092 |
| closures | 0.2805 | 0.2870 | 1.023 |
| allocations | 0.2460 | 0.2465 | 1.002 |
| vector_arithmetic | 0.2425 | 0.2545 | 1.049 |
| environment_lookup | 0.1870 | 0.1875 | 1.003 |

Observed median differences range from about 0% to 9% slower. Samples vary and overlap. These measurements do **not** justify a claim of negligible serial overhead. An earlier apparent allocation regression did not reproduce under this controlled-order rerun.

## Parallel ordinary R evaluation

The workload runs eight independent R loops of one million iterations, with scalar arithmetic in ordinary R code. The main-thread function is warmed using default JIT settings. Workers preserve its bytecode; worker-side JIT compilation remains disabled. Each pool is warmed before the three measured repetitions. Startup is excluded.

| Execution | Median elapsed, s | Speedup vs main lapply | Process RSS, MiB |
| --- | ---: | ---: | ---: |
| Main lapply, default JIT | 0.858 | 1.00 | 61.3 |
| 1 worker(s) | 0.905 | 0.95 | 108.4 |
| 2 worker(s) | 0.473 | 1.81 | 158.8 |
| 4 worker(s) | 0.258 | 3.33 | 254.8 |
| 8 worker(s) | 0.157 | 5.46 | 444.7 |

Eight workers achieved 5.46× the normal serial main-interpreter throughput on this workload, or 5.76× the one-worker throughput. The eight-worker sample used roughly 445 MiB RSS, compared with 61 MiB before starting workers. These are per-process RSS measurements, not private physical-memory attribution.

## Startup and small tasks

| Workers | Pool growth + first job, ms | 200 tiny jobs, ms | Amortized microseconds/job |
| --- | ---: | ---: | ---: |
| 1 | 60 | 8 | 40 |
| 2 | 146 | 14 | 70 |
| 4 | 238 | 13 | 65 |
| 8 | 610 | 21 | 105 |

Startup rows grow an existing pool sequentially from 0→1→2→4→8 workers. They are single observations, not fresh-process pool-start medians. Small-task measurements include capture, scheduling, execution, and result restoration; they do not isolate the queue itself. More workers can make these tiny tasks slower.

## Sharing and correctness

- A 16,000,000-byte atomic vector was shared into a worker and back as a result. Recorded descriptor data was 19,872 bytes on input and 19,080 bytes on output. Main/result copy-on-modify changes remained independent.
- A deliberately unsafe raw-pointer native mutation on the main interpreter waited for active readers. Completed result snapshots retained their values after the original input was mutated.
- Ordinary closures, for/while/if, default arguments, unused promises, lists, local environments, local superassignment, then-dependencies, error recovery and overlapping main/worker allocation and GC passed.
- mtlapply matched lapply for tested names, dots, empty inputs, NULL results, character function names and lazy unused dots.
- Independent bridge tests covered lexical operator rebinding, aliases, environment attributes/cycles, preserved compiled bodies, and frequent main/worker GC.
- Lifecycle tests covered cancellation, abandoned dependencies, shutdown with infinite work, SIGINT, completion descriptor readiness, fork rejection, and preservation of environment variables and locale.
- Pristine-built fixture tests covered native-callback submission rejection, callback unwind recovery, custom allocator lifetime/failure rollback and custom connection lifetime gates.

## Build limits

The tested threading backend is Linux/glibc with shared libR. Eight workers required startup `GLIBC_TUNABLES=glibc.rtld.optional_static_tls=16384:glibc.rtld.nns=16` in this container. This initial implementation copies object-graph metadata, shares supported atomic payloads, and initializes independent interpreter sessions. It does not yet establish general worker execution of CRAN packages, S3/S4 objects/methods, arbitrary native callbacks, or full Shiny integration.

Raw serial batches, parallel timings, JSON summaries, source/build fingerprints and test logs are in `../tests/native-thread/evidence/`. Portable test sources and the ABBA runner are in `../tests/native-thread/`. The full upstream suites passed before the last scheduler-only orphan-cancellation refactor; the rebuilt final scheduler passed the targeted lifecycle regression and was used for the final measurements. No ASan/TSan or long-running production soak was performed.
