# Native threads follow-up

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
- [ ] Repeat the multiworker tests with the packaged build. Separate
  correctness, jobs in flight and measured simultaneous CPU execution.
- [ ] Repeat the 200-package comparison using the installer and the same
  stock-built binaries, both in the session and inside background().
- [ ] Check clean builds with and without threads, the ABI, GC stress,
  sanitizers, the R suite and scaling from one to five workers.
- [ ] Refresh the guide, website, draft email and validation evidence
  using the measurements from this build.

## Previous preview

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
