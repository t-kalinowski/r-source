# Runtime redesign checkpoint

## Status, 27 December 2026

The later validation run for `6f25a797c5` is stopped. Its
[checkpoint](pending/validation-6f25a797c5/README.md) records five
completed 137-check suites, the rebuilt installer, the passing
supplements and the interrupted work. Final benchmarks have not started.

The latest complete validation used `edd2341600`. Two regular builds,
the Ubuntu installer and ASan, TSan and UBSan builds passed the same
137 native-thread checks. Upstream, strict-barrier, ABI and package
checks completed for that revision.

Later source changes through `4532e5779a` have focused public checks
and paired measurements. The failed-startup cleanup at `5cc107b261`
passed its public failure and retry regression and 17 focused checks
in each regular, ASan and TSan build. These later changes still need
the complete build and test matrix, a new installer and final combined
measurements.

The [current checklist](../../../../TODO.md#runtime-redesign-checkpoint-27-december-2026)
tracks the remaining work. The [pending work](pending/README.md)
preserves unfinished tooling, report drafts and experimental changes.
The CPU-affinity mutex selector, interpreted extraction and grouped
promise-publication trials remain unmerged.

The performance goal remains open. The
[literal two-input study](dispatch/literal/README.md) at `edd2341600`
still takes longer than `lapply()`. Individual studies do not establish
a general speedup for the combined runtime.

## Earlier checkpoint, `4f4d549cc5`

The sections below describe this earlier revision and its measurements.
Their verification status does not describe the current source.

The runtime through `4f4d549cc5` implements pinned, stackful worker evaluations,
cooperative scheduling, direct indexed map results, allocation retirement by
page, coordinated shared collection, and lazy supplied map arguments evaluated
by their caller. The main thread remains the coordinator. Per-input random
streams remain reproducible. Automatic local collection still reclaims private
temporaries because the measured all-joint alternatives were slower.

The performance goal remains open. Tiny maps still cost more than `lapply()`.
Some allocation-heavy and interpreted workloads regressed against the previous
threaded revision. These measurements do not establish linear scaling or a
general performance improvement for the final runtime.

## Verification

- The earlier scheduling checkpoint, `149ffa66bf`, passed 135 native-thread
  checks and the upstream `make check` suite. Its exported symbol names and
  types matched stock R. Eleven changed C files passed compilation checks with
  native threads disabled.
- Subsequent lazy-argument and nested-RNG changes passed focused public map,
  promise, RNG, GC, native-call and nested-stack tests. Nested lazy arguments
  were checked at widths 1, 2 and 5, with both supported RNG kinds and
  interpreted and byte-compiled functions.
- The selected page-allocation and binding-cache changes passed 46 public
  suites and two additional public alias and reuse checks before integration.
- On `4f4d549cc5`, a fresh build passed `live-map`, `map`, `rng-streams`,
  `shared-promises`, `nested-map`, `live-gc`, `shared-pages`, `live-pressure`,
  `live-bytecode-replacement`, `legacy-native`, `concurrent-native` and
  `nested-stacks` with a protection-stack limit of 30,000.
- Bounded lifecycle checks cover vector and cons memory limits, temporarily
  inhibited GC in an ALTREP callback, and collection after fork.
- Earlier stack checkpoints passed targeted AddressSanitizer and
  ThreadSanitizer checks. The final selection has not had a fresh complete
  sanitizer run, upstream test run, or performance comparison.
- Documentation scripts received syntax checks. The changed Quarto website
  has not been rebuilt or exercised in a browser at this checkpoint.

## Recorded measurements

The CSV files are provisional studies on an Intel Core i7-8700K with GCC and
`-g -O2`, with OpenBLAS and OpenMP restricted to one thread. Other activity on
the host contributes variability. See [the benchmark guide](../../map-benchmark.md)
for workload definitions, collection accounting and reproduction commands.

- `paired-maps.csv` summarizes two rounds comparing stock R, `e898f6b99e`
  (`baseline`) and the frozen lazy-argument checkpoint `c459cdf55a`
  (`candidate`), at widths 0, 1, 2 and 5. The later nested-RNG, page-allocation,
  binding-cache and pressure fixes are absent from that candidate.
- `staged-maps.csv` compares coordinated GC (`gc3`), bulk allocation
  retirement (`stage4`), direct result writes (`stage5`) and lazy arguments
  (`stage7`). Three short rounds use two workers. These are intermediate
  snapshots rather than independent final configurations.
- `ownership-experiments.csv` compares intermediate page and binding-cache
  experiments in four short rounds with two workers. The final selection
  retains page reservation and binding ownership checks at cache fill.
  Getter changes and private reference-count changes were not selected.
- `parked-evaluations.csv` records the earlier frozen lazy-argument runtime
  with increasing numbers of parked evaluations. It predates the pressure
  fixes, and must not be read as a final retained-memory measurement.

The pressure regressions separately demonstrated reclamation between resumed
map jobs and during repeated overwrites of one shared binding. Those tests use
gates to exercise the supported public paths. The final fixes also reject
retained results above configured heap limits and defer pressure collection
while an ALTREP callback temporarily inhibits GC.

## Semantic boundaries

Warnings and messages from supplied lazy expressions use the caller's
condition handlers in a parallel map. Catch or suppress them in the expression
or around `mtlapply()`. A handler inside `FUN` can catch an error from a supplied
argument. Evaluation order and timing of supplied expressions remain
schedule-dependent.

Pinned evaluations retain their native, bytecode and protection stacks while
parked. Waiting releases an execution slot. No dependency graph is maintained,
so a true circular wait requires cancellation. An independently retained child
future can continue after its parent is cancelled.
