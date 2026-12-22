# Native threads follow-up

## WIP checkpoint, 22 December 2026

The runtime is committed through `0964589760`. Installer `c6c8fefdf3`
adds the updated help and design notes. Harness `4651f6078e` records short
host calls and promotion separately and fails on any unexpected mismatch
in the supported default scenarios. The homepage changes at this
checkpoint are WIP. Its input CSVs and public reports still need updating.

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

### Verified on the current runtime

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
  all 42 installed headers were identical. Review the retained debug ABI
  reports when writing the public summary. They also describe internal
  type changes and DATAPTR's out-of-line implementation.
- [x] Pass the complete native-thread runner on the clean threaded build,
  including lifecycle and optional package checks, with 125 PASS lines.
- [x] Exercise the updated homepage with staged diagnostic CSVs and the
  previous preview image. The public browser check failed for the missing
  worker details before the changes, then passed after them.

### Pending work and implementation notes

- [ ] Copy the final package `results.csv` and `workers.csv` into the
  repository and refresh the compatibility README. Archive historical
  results before replacing them. Label the old worker investigation as
  historical. The homepage now requires `workers.csv`, which is currently
  absent from the repository, and rejects any nonmatching default result.
- [ ] Run the prepared 16-expression CPU comparison on the final
  installer using the package subagent. The earlier `scoped15` experiment
  matched all 70,896 default answers and showed adjusted CPU overlap in
  84/96 processes. Twelve short width-two runs were inconclusive. Those
  timings predate the preserved-object fix and remain diagnostic.
- [ ] Run the native-thread suite against the extracted final installer,
  then repeat upstream `make check-all`, Docker archive checks and rig
  install/remove checks. The earlier installer `091949aa6e` passed all
  29 upstream package checks and the rig checks. Its results do not cover
  the later short-host-call change.
- [ ] Measure the final build at one through five workers on idle
  physical cores. Use the prepared `measure-release` script for the
  bootstrap with shared writes, scoring-only control, homepage examples,
  larger samples and single-worker controls. Do not overlap CPU timings
  with builds or package tests.
- [ ] Refresh the website timings, guide datasets, validation report and
  R-devel email from that evidence. They still contain measurements and
  some package claims from `e94a278795`. Preserve historical profiles with
  their actual build identifiers. The current homepage browser check
  covers staged data, not the final published files.
- [ ] Render and check the final homepage and guide. Inspect desktop and
  mobile layouts, copied R examples, local downloads and release links.
- [ ] Assemble a local preview, installer, Docker archive, checksums,
  email draft and evidence archive. Commit the refreshed evidence and
  docs. Nothing has been pushed, tagged, published or emailed.

### Scratch files for resuming

The scratch root is
`/home/tomasz/.codex/visualizations/2026/12/17/01a28597-c451-7870-b0fe-d4e407142659`.
Paths below are relative to it.

- `unified/c6c8fefdf3/dist/r-threads-0.1.3-pre.c6c8fefdf3-amd64.deb`
  has SHA-256
  `b3acbcfd834188df0ef1f12b71050b03772eced5a1910000a081ee8c1941d16c`.
- `worker-probe-study/unified/c6c8fefdf3/README.md` records the final
  installer comparison. Its CSVs, per-job logs, independent checks,
  `concurrent/` and `bit64/` retain the results. The harness snapshot is
  `worker-probe-study/unified/c6c8fefdf3-study/`.
- `worker-probe-study/unified/c6c8fefdf3-study/overlap/run.sh` is ready for
  the final package CPU measurement. Keep package work delegated.
- `worker-probe-study/unified/overlap/scoped15/` holds the earlier CPU
  measurements. `worker-probe-study/unified/scoped15/` holds its replay.
- `unified/san-0964589760/`, `unified/san-0964589760.log`,
  `unified/memcheck-scoped/report/` and
  `unified/c6c8fefdf3/checks/` retain the sanitizer, Memcheck, clean-build
  and ABI evidence. No command remained running at this checkpoint.
- `unified/{fullsuite,instsuite,bundle,measure-release}` are prepared
  verification scripts. `unified/h.js` records the command helper paths.
  Set `H=c6c8fefdf3`, `VERSION=0.1.3-pre.c6c8fefdf3` and the corresponding
  `D=.../unified/c6c8fefdf3` before using these scripts. Review required
  environment variables in each script.
- `unified/c6c8fefdf3/dev/` is the staged homepage with diagnostic data.
  `checks/home-red.log` and `checks/home-compare.log` under the same build
  directory retain its public browser checks.
- `work-e94a278795/` holds the previous distribution, rig, page,
  preview-assembly and benchmark scripts. Adapt their build identifiers
  explicitly before reuse.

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
- [ ] Check clean builds with and without threads, the ABI, GC stress,
  sanitizers, the R suite and scaling from one to five workers.
- [ ] Refresh the guide, website, draft email and validation evidence
  using the measurements from this build.

## Previous preview

The checked items in the following sections describe the earlier
`e94a278795` preview. Pending validation of the current build is tracked
above.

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

## Measure the current behavior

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
- [x] Refresh the [homepage](doc/native-threads-site/index.html) and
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
