# Native threads follow-up

## Runtime redesign checkpoint, 27 December 2026

This section records the current redesign. The older dated checklists below
describe their own revisions. The latest complete validation is at
`edd2341600`. Later changes have focused checks and paired measurements,
with final verification still pending.

Validation of committed runtime `6f25a797c5` is stopped at this checkpoint.
Its file tree matches `595940359e`. The
[saved results and workflows](tests/native-thread/evidence/runtime-redesign/pending/validation-6f25a797c5/README.md)
identify the completed checks and remaining work. No final benchmark
timings were collected. Both runtime branches are committed and pushed.

- [x] Use one shared map descriptor and atomic input counter, with one
  direct store per answer. Keep parked evaluations rooted and pinned to
  their original OS worker. Compare dispatch, allocation retirement and
  direct stores in the [stage study](tests/native-thread/evidence/runtime-redesign/stages/README.md).
- [x] Keep map arguments lazy, force requested expressions on their caller
  and preserve the caller's RNG across nested waits and native callbacks.
  Exercise forwarded arguments, duplicate readers and escaped closures
  through the [public tests](tests/native-thread/README.md).
- [x] Apply width changes to queued work, prefer a requested future and
  withdraw that preference when its waiter is cancelled. Reuse stacks
  between completed jobs and keep one runner ready for successive map
  inputs on each worker.
- [x] Coordinate session collection with active and parked evaluations.
  Retain private collection after the
  [temporary-allocation comparison](tests/native-thread/evidence/runtime-redesign/stages/README.md#why-automatic-private-collection-remains).
  Enforce heap limits on pending answers, shared assignments and
  operations that switch a worker to the session heap.
- [x] Preserve interactive exit cancellation, `.Last()` unwinds and worker
  requests during shutdown. Reject inherited pools after `fork()`, detach
  the child's pipe and preserve the parent's jobs and descriptors.
- [x] At `edd2341600`, pass all 137 native-thread checks on two regular
  builds, the Ubuntu installer and ASan, TSan and UBSan builds. Complete
  upstream, strict-barrier, ABI and package checks for that revision.
- [x] At `6f25a797c5`, pass all 137 checks on the regular, GCC 14, ASan,
  UBSan and installed Ubuntu builds. Both local regular builds passed
  all 71 upstream check results and matched stock R's public headers
  and 1,256 exports. ASan also passed seven additional evaluator and wait
  probes and six shutdown leak checks.
  Pass serial and unavailable-backend checks with native threads disabled.
- [x] Pass all nine upstream `test-Gct` comparisons. Pass 225 heap-limit
  checks and 90 distinct scheduling and startup checks across the two
  regular builds and three sanitizers. Compile all 23 changed C files
  with write-barrier checking enabled. Match the 1,272 serial fixtures
  and verify 80 maps on the fresh regular build. The native-disabled
  build also passed 71 upstream results and the 1,272 serial fixtures.
- [x] Rebuild the Ubuntu installer for `6f25a797c5`, pass its 137-check
  public suite and compare 2,218 answers from 200 packages with stock R.
  Save the installer checksum and the additional startup-retry result
  in the validation checkpoint.
- [x] Measure pool process checks, stack reuse, lazy readers, publication,
  shared writes and individual and sustained maps separately. Record
  losses as well as gains. The
  [literal two-input comparison](tests/native-thread/evidence/runtime-redesign/dispatch/literal/README.md)
  still misses the goal of beating `lapply()`.
- [x] At `5cc107b261`, release notification descriptors when pool startup
  fails and permit a later successful submission. The
  [public regression](tests/native-thread/evidence/runtime-redesign/dispatch/startup/failure.R)
  first reproduced two leaked pipe ends per rejected attempt. It and
  17 focused checks passed in each regular, ASan and TSan build.
- [x] Save [unmerged trials](tests/native-thread/evidence/runtime-redesign/pending/trials/README.md),
  the [pending guide change](tests/native-thread/evidence/runtime-redesign/pending/guide-comparison.md)
  and [ownership tooling](tests/native-thread/evidence/runtime-redesign/ownership/README.md)
  with their measured results or remaining checks.
- [ ] Decide whether to select the pool mutex and polling policy from the
  workers' initial CPU affinity. The completed one- and six-CPU trials
  include 64 additional processes. Review individual calls and CPU use
  alongside continuous-loop gains before merging.
- [ ] Finish the TSan public suite, stopped after 46 of 137 checks, and
  its seven additional evaluator probes. Run the queued strict-barrier
  build and 24 checks, then complete the combined validation audit.
- [ ] Finish the installer's upstream package checks, stopped during
  `mgcv` after 28 of 29 packages passed. Complete the final installed
  file, executable-section and versioned-site audits.
- [ ] Complete the final combined comparisons against stock R,
  `e898f6b99e` and `a10bc7ef5e`. Include serial controls, literal calls,
  idle CPU, automatic GC, peak and retained memory, and ownership costs.
- [ ] Apply the saved guide comparison only after verified final data
  exist. Finish the reports and run the guide checks at all four screen
  widths. The prepared change remains an unapplied patch, with no preview
  CSV committed.
- [ ] Complete an independent indexing comparison on the combined runtime
  before deciding whether to merge interpreted scalar extraction. This
  comparison has not run. The grouped promise-publication trial remains
  unmerged after arithmetic slowed by roughly 12–19%.

## Nested maps and futures, 25 December 2026

- [x] Run [nested maps](tests/native-thread/nested-map.R) on the calling
  worker with their own input index and random streams.
- [x] Let workers call [`background()` and `then()`](tests/native-thread/nested-futures.R).
  Publish the closure, captured frames and supplied arguments before
  queueing the child so it can run alongside its caller or outlive it.
- [x] Let [`wait()` and `wait_any()`](tests/native-thread/nested-wait.R)
  run the caller's own queued children in the same slot. Trace suspended
  callers during collection and reject wait cycles.
- [x] Let workers [catch the original condition](tests/native-thread/nested-conditions.R)
  and cancel futures. Only the session consumes queued warnings.
- [x] Honor [`--max-ppsize`](tests/native-thread/nested-stacks.R) on each
  worker. Nested calls share the space reserved for overflow handlers.
  Check repeated recovery at limits of 30,000 and 90,000 entries.
- [x] Pass all 136 [native-thread checks](tests/native-thread/run.sh) on
  the development build, including three optional package checks.
- [x] Run [`gc()` with a full pool](tests/native-thread/nested-pool.R)
  while every worker runs a child in its own slot. Reuse a worker after
  [deeply nested waits](tests/native-thread/nested-depth.R) raise
  `CStackOverflowError`. List the nested cases in
  the [test coverage table](tests/native-thread/README.md#coverage).
- [x] Update the [help](src/library/base/man/background.Rd),
  [design notes](PROJECT.md), [API reference](doc/native-threads.md)
  and [guide](doc/native-threads-guide/index.qmd) to describe worker
  submission, which jobs a worker can wait for and how cancellation
  affects a child running in the same slot or on a different worker.
  Test the guide at four widths and run its copied examples in R.
- [x] Run the [eight nested cases at `7e18ceaeef`](tests/native-thread/evidence/2026-12-25-7e18ceaeef/validation.md)
  under AddressSanitizer, ThreadSanitizer and Memcheck. The other 124
  standalone checks also passed under both sanitizers.
- [x] Repeat the [installer and package checks](tests/native-thread/evidence/2026-12-25-7e18ceaeef/validation.md#installer-and-packages)
  at `7e18ceaeef`. All 133 required installer checks, 29 upstream
  package checks and 2,218 comparisons with stock R passed.
- [x] Complete matching minimal builds with threading enabled and
  disabled. Both retain all 42 installed headers and 1,256 exports.
- [x] Investigate the [ThreadSanitizer crash](tests/native-thread/evidence/2026-12-26-tsan-chain/README.md)
  in the 4,096-continuation extension to `nested-depth.R` at
  `71e5ee9db8`. Ubuntu GCC implicitly enables `_FORTIFY_SOURCE=3`,
  redirecting nonlocal jumps to `__longjmp_chk`, which the tested
  sanitizer runtime does not intercept. The recorded function stack
  fills and faults in `__tsan::FuncEntry`. With
  `CPPFLAGS=-U_FORTIFY_SOURCE`, the unchanged extended test passes,
  including both interpreted and compiled execution.

## Shared heap, 23 December 2026

- [x] Keep thread-local allocation areas in a single heap across calls.
  Workers trace local roots independently and stop at shared objects.
  Publish only the reachable nodes. The session links each size class
  into its own allocation list without moving the results.
- [x] [Size the local collection threshold](tests/native-thread/evidence/2026-12-22-6a0df430f3/sizing.md)
  for short-lived objects and grow it when many survive. Recycle
  slots on idle mixed pages in a full collection. Include parked
  workers in the live cell totals reported by `gc()`.
- [x] [Isolate the cost of timing each lookup](tests/native-thread/evidence/2026-12-22-6a0df430f3/paths.md).
  Futures and maps use the same direct reads. A future still counts
  every lookup and reports the number timed as `timed_requests`.
- [x] Reuse freed vector storage of the same byte size across types.
  Each worker can retain 1 MiB of these blocks and 1 MiB of empty
  pages. These limits exclude live results, stack storage and memory
  retained by the system allocator.
- [x] [Validate the runtime and installer](tests/native-thread/evidence/2026-12-23-af6c8ed70b/validation.md)
  at `af6c8ed70b`. All 2,218 comparisons of the unchanged package
  binaries matched. The extra debug build still has two exceptions.
- [x] [Rerun the benchmarks](tests/native-thread/evidence/2026-12-23-af6c8ed70b/README.md)
  at widths one through five. The 66,000 futures triggered 180,000
  local collections, 135 young session passes and 15 joint passes.
  Joint pauses occupied 0.43% of the combined batch time. Both the
  argument and uneven loops ran 4.86× as fast as stock at five workers.
- [x] [Measure direct reads while the caller runs R](tests/native-thread/evidence/2026-12-23-f0731857c0/README.md).
  At `f0731857c0` the free-variable loop took 42.6% less time than at
  `af6c8ed70b` while the session summed a separate vector.

## Atomic reference counting, 22 December 2026

- [x] [Measure the cost of atomic updates](tests/native-thread/evidence/2026-12-22-atomic-refcount/README.md)
  in isolated builds at `cc33ee15e1`. Switching updates on in the same
  executable changed the time for the two compiled loops by less than
  1% at every width. List allocation took 5.1% longer in serial R and
  3.6–4.6% longer with one to five workers. Both experimental policies
  passed the 125 native-thread checks.
- [x] Store the maximum on first borrow, keep the owner from overwriting
  it and remove the session's delayed scan of borrowed values. A warmed
  read-only job can now finish without closing binding tables.
- [x] [Count the updates](tests/native-thread/evidence/2026-12-22-bb17e60372/README.md)
  at `bb17e60372`. The warmed demos made 171,280,067 attempts to adjust
  counts and recorded zero retries. Simultaneous first readers can store
  the maximum more than once. No further updates are needed for that value.
- [x] At `0989f693af` drop the second pass over references in a result.
  Returning a list with 524,288 references to a single vector took the
  session 135,506 instructions, down from 10,097,048.
- [x] [Validate the installer and runtime](tests/native-thread/evidence/2026-12-22-2005a248a3/validation.md)
  at `2005a248a3`. An unchanged names pointer no longer triggers a
  write error in `tidyselect`. All 2,218 original comparisons and 200
  warm worker calls matched. The separate `watcher` test verified
  shutdown in 120 processes.
- [x] [Compare the final build](tests/native-thread/evidence/2026-12-22-2005a248a3/README.md)
  with the earlier fork and stock R. At five workers 60 π futures
  took 23.5% less time than before and the list loop took 4.4% more.
  Restoring the old read barrier on completion in one binary accounted
  for most of the difference in the futures example.
- [x] [Count automatic collections](tests/native-thread/evidence/2026-12-22-2005a248a3/README.md#when-did-workers-have-to-stop-for-gc)
  across 66,000 futures. The list loop made 9,000 private collections
  and no joint passes. When the caller allocated 60 MiB per batch too,
  joint pauses took 1.51% of elapsed time at five workers. The
  [runtime guide](doc/native-threads-guide/README.md) shows all widths.

## Serial overhead, 22 December 2026

The [profile](tests/native-thread/evidence/2026-12-22-0a1e91c538/README.md)
compares stock R, the preview and the optimized interpreter. The local
preview and its downloads still describe `c6c8fefdf3`.

- [x] Profile the same warmed R calls with and without threading
  compiled in. The original slowdown occurred on CPU before any jobs
  existed. The stack and heap selectors, thread-local counters and
  ownership checks account for much of the additional work.
- [x] Reduce that work in the shared evaluator. At `8df4218898` the
  serial gaps to stock were 4.7% for arithmetic, 14.7% for closures and
  12.8% for allocations. Vector arithmetic was within 1% and environment
  lookup took 21.5% less time than stock.
- [x] Keep the 42 installed headers and 1,256 minimal-build exports
  unchanged with and without threading. The debug ABI reports match the
  corresponding preview reports after normalizing source line numbers.
- [x] Pass 125 checks on the development build and 123 on the extracted
  Ubuntu installer. Run all 122 R scripts under each of AddressSanitizer
  and ThreadSanitizer, nine focused Memcheck cases and 17,920 concurrent
  binding replacements. Check GCC at `-O0` and Clang 18 at `-O2` on the
  affected interpreter, allocator, frame, context and arithmetic files.
- [x] Repeat the [bootstrap instruction profile](tests/native-thread/evidence/2026-12-22-8df4218898/README.md#effect-on-a-parallel-bootstrap).
  At `8df4218898` the five-worker map took 6.31% more instructions than width one.
- [x] Finish upstream checks offline (29 packages OK) and the delegated
  package replay in the original stock environment (2,218/2,218 matches).
  The extra strict-barrier build reproduced two preview exceptions in
  122 scripts. See the [validation notes](tests/native-thread/evidence/2026-12-22-8df4218898/README.md#validation).
- [x] At `0a1e91c538`, check the native scope before the job count
  on reference updates and initialize new object headers in one step.
  On an idle host the gaps to stock fell to 1.0%, 10.4% and 10.1%.
  All 210 serial results matched and the worker study recorded 345
  observations at widths zero through five. Forced alignment helped
  the compiled argument loop but slowed arithmetic. Keep the default.
- [x] Repeat both minimal builds at `0a1e91c538`, both sanitizer suites,
  nine Memcheck cases, all 125 development checks and concurrent updates.
  The installed headers, exports and normalized debug reports matched
  the previous builds.
- [x] Pass the updated guide at four screen widths and the homepage
  checks with the preview image. Record the [example timings](tests/native-thread/evidence/2026-12-22-0a1e91c538/README.md#website-examples-on-matched-builds).
  The five-worker bootstrap took 6.76% more instructions than width one.
- [x] Isolate the [remaining costs](tests/native-thread/evidence/2026-12-22-0a1e91c538/README.md#what-remains).
  Assuming session execution across 19 files brought closure and
  allocation instruction counts within 1% of stock. Removing only
  the promise writer check saved 0.7% of closure instructions.
  A combined promise update would still need to check ownership
  after evaluation, when a frame may have become shared.
- [x] Finish [validation](tests/native-thread/evidence/2026-12-22-0a1e91c538/README.md#validation)
  at `0a1e91c538`. All 29 upstream packages passed offline, the
  installer passed 123 checks and all 2,218 package results matched.
  The strict-barrier build reproduced both earlier exceptions.
- [x] Time the [three installations](tests/native-thread/evidence/2026-12-22-0a1e91c538/README.md#extracted-ubuntu-installers)
  in forward and reverse order, then in all six orders on CPU 3.
  All 840 answers matched. The optimized installer took 24–28%
  less time than the preview on the three original slow cases.
  The pinned vector test took 5.4% longer than stock. The math
  library and `Rsqrt` accounted for much of the sampled time
  difference despite nearly identical instruction counts.

Scratch data are in `unified/serial-study/`. Keep the serial-only
diagnostic libraries separate from any threaded run.

## Linux x86-64 preview validation, 22 December 2026

The runtime is committed through `0964589760`. Installer `c6c8fefdf3`
includes the updated help and design notes. Harness `4651f6078e` records
short host calls separately from promotion. Later commits include the
[validation report](doc/native-thread-validation.md), [package results](tests/native-thread/compatibility/README.md),
[example timings](tests/native-thread/evidence/examples/README.md) and
[matched builds](tests/native-thread/evidence/2026-12-22-c6c8fefdf3/README.md).
No runtime changes were made during validation. The preview is local.
Nothing was pushed, tagged, deployed or emailed.

### Current design and findings

- The session and workers use the same evaluator and public C functions.
  Each calling interpreter supplies its own execution state and private
  allocation pages. Ordinary lookups remain dynamic.
- Under the default native policy, unreviewed routines run on the session
  thread while peers pause. Workers resume after a short native call.
  An operation requiring the session heap promotes that invocation and
  keeps peers parked through the end of its future or current map input.
- `thread_info(job)` now distinguishes `host_calls`, `promoted` and
  `exclusive`. Exclusive access can be brief. These counters alone do
  not prove parallel execution.
- Preserved objects must become shared before a host call returns, even
  when the only reference is in DLL static storage. The regression for
  another worker retrieving such an object crashed before the fix in
  `0964589760` and now passes.
- `6b2fbad26c` prevents speculative reads of the session's top-level
  context during worker frame inspection. `16c167526e` applies the same
  promise metadata protocol to named bindings and dots. Both changes have
  public regressions that reproduced ThreadSanitizer findings first.
- Retain the default `threads.native = "auto"`. Selected registration
  handles allow concurrency without rebuilding a package. Blanket opt-in
  still fails for V8 and rstan, and earlier bit64 formatting controls
  returned incorrect answers under blanket concurrency.

### Verified on the preview runtime

- [x] Build the Ubuntu x86-64 installer at `c6c8fefdf3`.
- [x] Delegate the complete package replay using the installer and
  unchanged stock-built binaries. All 200 probes matched in each of five
  candidate scenarios. Another 348 answers at width two and 870 at width
  five matched, for 2,218 candidate answers in total. The 26 documented
  exclusions apply only to repeated calls with conflicting shared state.
- [x] Check saved stock values, 2,949 native registrations, 141 native-file
  hashes, all 1,258 packaged runtime exports and the 453 imports from
  ranked package DLLs. All passed. The internal `R_FunTab` size differs.
- [x] Record the cold-job paths. Of 200 probes, 44 needed no pause,
  41 resumed after short host calls and 115 promoted. Repeated callr and
  sass operations warned about shared directories but returned the
  expected bytes. One operation per package does not establish full
  compatibility or general thread safety.
- [x] Run the separate blanket opt-in diagnostic. It matched 198/200
  probes, with R errors for V8 and rstan. Default and selective bit64
  controls each matched all 24,576 answers. Selected arithmetic used zero
  host calls. Formatting still ran on the host.
- [x] Pass all 122 R scripts under both ThreadSanitizer and
  AddressSanitizer. Pass the three focused Memcheck runs, including
  native preserves and shared dots. Discard the earlier incomplete
  `san-scoped` wrapper run, which found only two tests.
- [x] Complete clean builds with and without threading. Both retained
  all 1,256 exports in the matching-configuration stock comparison and
  all 42 installed headers were identical. The debug ABI reports flag
  private type changes, the size of `R_FunTab` and the out-of-line
  implementation of `DATAPTR` in the threaded build.
- [x] Pass the complete native-thread runner on the clean threaded build,
  including lifecycle and optional package checks, with 125 PASS lines.
- [x] Run all 123 checks on the extracted installer. Repeat upstream
  `make check-all` with the same executable code in `libR.so`. All
  29 package checks reported `Status: OK`. Exercise 17,920 shared
  replacements with concurrent readers and GC.
- [x] Load the saved Docker archive, verify all 1,960 installed files
  against the extracted package, run the distribution checks and test
  install, run and removal via rig. Stock R remained the default.
- [x] Record `results.csv` and `workers.csv` and preserve the previous
  results and worker study under their original revision. The delegated
  CPU experiment matched 70,896 answers per study. For 16 selected
  operations the adjusted CPU measurements showed overlap in 84/96
  runs, then 82/96 in the portable reproduction. Short calls can be
  inconclusive even when multiple jobs are running.
- [x] Measure widths one through five on six physical cores without
  overlapping builds or package tests. With five workers, π ran 4.46×
  as fast as the fork's `lapply()`. The small bootstrap reached 3.87×,
  the larger bootstrap 4.57×. The first two reached 4.26× and 2.85×
  against stock R. Stock R won on tiny maps.
- [x] Profile the bootstrap. Five workers executed 7.19% more instructions
  than a width-one map. Setup and return took 14.3% of the small map
  and 0.6% of the larger one. Scoring alone made zero session requests.
  The 12-draw cache variants both made 24 requests at widths two to
  five. For 200 draws, publishing once reduced 400 requests to zero
  and the five-worker median from 13.92 to 1.44 ms including publication.
- [x] Update the homepage, guide, validation report, release notes and
  [R-devel draft](tools/native-threads/r-devel.txt). Run the downloaded
  scripts, copied examples and draft examples in the packaged runtime.
  Check all 200 selector entries on phone and desktop. Render from a
  clean Git archive and exercise the site and guide at four widths each.
- [x] Collect the local HTML preview, stock comparisons, scripts, raw
  profiles, package reports, installer, Docker archive and checksums.
  Verify the offline links and regenerate the reported numbers from
  the raw observations.

### Next engineering questions

- In 475 of the 870 jobs at width five, workers held exclusive access
  through completion. Separate work that truly needs the session heap
  from work that can safely return to the worker. Preserve the default
  policy and compare both results and CPU overlap when testing changes.

### Local evidence

Paths are relative to the validation workspace for this branch.

- `native-threads-c6c8fefdf3/index.html` uses local downloads and notes.
  `site/index.html` is the Pages build with future release URLs. The
  preview includes `measurements.zip`, the package replay archive under
  `compatibility/`, and validation logs under `verification/`.
- `unified/c6c8fefdf3/dist/r-threads-0.1.3-pre.c6c8fefdf3-amd64.deb`
  has SHA-256
  `b3acbcfd834188df0ef1f12b71050b03772eced5a1910000a081ee8c1941d16c`.
  The Docker archive and `SHA256SUMS` are in the same directory.
- `worker-probe-study/unified/c6c8fefdf3/` holds the stock comparisons,
  opt-in checks and timing data. The sibling `c6c8fefdf3-study/` holds
  the harness and `c6c8fefdf3-overlap-reproduction.tar.gz` includes both
  CPU runs. Keep package experiments delegated.
- `unified/san-0964589760/`, `unified/memcheck-scoped/report/` and
  `unified/c6c8fefdf3/checks/` hold the sanitizer, Memcheck and build
  evidence. `unified/c6c8fefdf3/` also holds the benchmarking and
  preview assembly scripts.

## Unified interpreter and existing package binaries

- [x] Compile the evaluator and public C API once. Select the calling
  interpreter's protection stack, allocator, handlers and execution state
  inside libR. Preserve the stock exported symbols.
- [x] Give each map position and future its own random stream. Exercise
  draws made in R, in a stock-built DLL and across callbacks.
- [x] Support ordinary registered calls, named routines, .C, .Fortran
  and cold namespace loads without replaying an expression.
- [x] Exercise simultaneous calls through the public C API in stock-built
  DLLs. Record exclusive access separately from result equality.
- [x] Check thread-affine libraries, process state and nonlocal exits from
  nested native callbacks. The default runs unreviewed calls on the host.
- [x] Keep temporary native preserves, C error handlers and binding
  metadata reads concurrent. Check opaque references after publication,
  cancellation and collection.
- [x] Repeat the multiworker tests with the packaged build. Separate
  correctness, jobs in flight and measured simultaneous CPU execution.
- [x] Repeat the 200-package comparison using the installer and the same
  stock-built binaries, both in the session and inside background().
- [x] Check clean builds with and without threads, the ABI, GC stress,
  sanitizers, the R suite and scaling from one to five workers.
- [x] Refresh the guide, website, draft email and validation evidence
  using the measurements from this build.

## Previous preview

The checked items in the following sections describe the earlier
`e94a278795` preview. Current results are tracked above.

The Ubuntu x86-64 preview at `e94a278795` includes the runtime changes
through `3a21228d94`. After warmup the 12-draw bootstrap with four
workers needs 24 session requests, one for each shared cache write
and option change. The scoring-only run needs zero. These counts come from
[`coordination.R`](tests/native-thread/evidence/examples/coordination.R)
on Linux x86-64. The latest grouped-read build passed all 119 native
thread checks. These results do not establish general thread safety.

## Verify the grouped-read change

- [x] Run the current build under AddressSanitizer and ThreadSanitizer,
  including `live-environments.R`, concurrent frame changes, collection,
  cancellation and the bootstrap example.
- [x] Add a public R test that retains an element returned by `mget()` or
  `as.list()` after the session removes its binding and runs `gc()`.
- [x] Check the worker handoff of grouped values with Memcheck. Confirm
  private boxed scalars and the group are attached to the session heap
  before a session collection or result publication.
- [x] Run all 119 native thread checks against the extracted installer.
- [x] Run `make check-all` in a clean Ubuntu build with local sockets
  enabled and no user startup profile. All 29 package checks passed.

## Measurements from the previous preview

- [x] Record fresh bootstrap counts and timings after warmup at one
  through five workers. Use the same inputs, physical cores and build
  settings for the previous commit and the current commit.
- [x] Profile any remaining gap from linear speedup on longer maps.
  Separate worker computation, shared writes, collections and result
  publication.
- [x] Check ordinary background reads while the session evaluates R,
  including S3 dispatch, environment metadata and `getOption()`. Check
  that repeated `resolved()` and `thread_poll()` add no session requests.

## Update what users see

- [x] Replace the historical coordination explanation in
  [`examples/README.md`](tests/native-thread/evidence/examples/README.md)
  with a clearly dated before-and-after table. Keep the original numbers
  labelled as measurements of `63aab4ed51`.
- [x] Update [`PROJECT.md`](PROJECT.md),
  [`native-thread-effects.md`](doc/native-thread-effects.md),
  [`native-threads.md`](doc/native-threads.md), and the
  [guide](doc/native-threads-guide/index.qmd). Ordinary reads can proceed
  while the session runs R. Workers can create canonical strings. Shared
  writes, new symbols, table resize and collection still coordinate.
- [x] Refresh the [homepage](doc/native-threads-guide/index.qmd) and
  [`native-thread-validation.md`](doc/native-thread-validation.md) from
  verified measurements. Render the guide and run both website checks.
- [x] Build the Ubuntu x86-64 package and Docker archive. Run the
  distribution checks in R and Rscript and verify that installing and
  removing the package with rig leaves stock R as the default.
- [x] Refresh the installation notes and [R-devel draft](tools/native-threads/r-devel.txt)
  with the verified behavior, timings and remaining limits.
- [x] Rerun the [200-package comparison](tests/native-thread/compatibility/README.md)
  against the packaged build. The same binaries matched stock R for all
  200 ordinary operations before and after a job.
- [x] Refresh the guide's longer loops with matching stock and threaded
  builds, including the serial control with four idle workers.

## Before announcing a release

- [ ] Enable Actions and Pages on the fork, then push the branch to
  test both Linux package builds. Follow the
  [publishing instructions](tools/native-threads/README.md).
- [ ] Verify the ARM64 image on Apple silicon and the x86-64 image
  on Windows with Docker Desktop. Local testing covered Linux x86-64.
- [ ] After reviewing the branch builds, tag the chosen revision, check
  the public downloads, checksums and Pages links, then review and send
  the announcement.
