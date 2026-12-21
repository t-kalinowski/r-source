# Native threads follow-up

Runtime changes are committed through `3a21228d94` and the retention
regression test through `d26380c3ef`. The warmed
12-draw bootstrap uses four workers and needs 24 session requests, one
for each shared cache write and option change. The scoring-only run
needs zero. These counts come from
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
- [ ] Rerun `make check-all` with local sockets enabled. The sandboxed
  run stopped in `misc-devel.R` when `serverSocket()` could not bind a port.
  Repeat the full native thread suite on the final build.

## Measure the current behavior

- [ ] Record fresh bootstrap counts and timings after warmup at one
  through five workers. Use the same inputs, physical cores and build
  settings for the previous commit and the current commit.
- [ ] Profile any remaining gap from linear speedup on longer maps.
  Separate worker computation, shared writes, collections and result
  publication.
- [ ] Check ordinary background reads while the session evaluates R,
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
- [ ] Refresh the [homepage](doc/native-threads-site/index.html) and
  [`native-thread-validation.md`](doc/native-thread-validation.md) from
  verified measurements. Render the guide and run both website checks.
- [ ] Build and smoke-test a downloadable Linux x86-64 package from the
  final commit. Update the installation instructions and draft R-devel
  email to match the verified behavior and remaining limits.
- [ ] Have the existing package-compatibility agent rerun its 200-package
  comparison against the final build. The published 200-package results
  cover the earlier preview at `1564cc5917`.
