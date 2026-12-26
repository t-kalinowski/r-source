# Nested maps and futures in R 4.6.2

These checks used Linux x86-64 and the interpreter at `7e18ceaeef`.
Subsequent commits through `71e5ee9db8` change tests and documentation.
The [development suite](../../run.sh) passed 136 checks, including
the three optional package checks. Stock R 4.6.2 compiled both native
fixtures. The threaded build loaded those same binaries.

## Nested execution

At test revision `7e18ceaeef`, all eight cases below passed under
AddressSanitizer, ThreadSanitizer and Memcheck. The other 124 standalone
checks also passed under both sanitizers. AddressSanitizer ran with leak
detection disabled. Memcheck reported zero errors in each nested case.

| Test | What it checks |
| --- | --- |
| [Maps](../../nested-map.R) | The outer input index and random stream survive inner maps, including errors and native callbacks. |
| [Submission](../../nested-futures.R) | A child can read a captured frame while its caller runs or after the caller returns. |
| [Waits](../../nested-wait.R) | Workers can run their own queued children, follow continuations and reject cycles. |
| [Conditions](../../nested-conditions.R) | A worker can catch the original error. The session still receives the warnings. |
| [Full pool](../../nested-pool.R) | With 1, 2, 4 and 8 occupied slots, collection preserves the waiting callers and their children. |
| [C stack](../../nested-depth.R) | After a C stack overflow, a new nested call succeeds on the same worker and all task records are released. |
| [Protection stack](../../nested-stacks.R), two limits | A caller and child that fit separately can overflow together, recover twice and keep using the worker. |

With `--max-ppsize=30000`, the session signalled a protection stack
overflow at `eaa5ce8e17` while the worker accepted the same call.
After `d787caaa8b`, both signalled `protectStackOverflowError` at the
requested limit. The suite also runs with `--max-ppsize=90000` to
check that a worker can use more than the default 50,000 entries.

The [additional selection case](../../nested-wait.R) at `d3b467c669`
passed in 12 fresh processes and under all three tools. It holds a
child inside `wait_any()` until the session publishes another job's
cancellation. The caller returns the index of the cancelled job and
can still read the child's value.

## Pending ThreadSanitizer investigation

The extension to [`nested-depth.R`](../../nested-depth.R) at
`71e5ee9db8` adds a chain of 4,096 continuations after recovering
from C stack overflow. It passes in the regular build, under
AddressSanitizer and under Memcheck. ThreadSanitizer instead receives
`SIGSEGV` in `__tsan::FuncEntry` on the session thread.

A separate process running only the continuation chain reproduces
the crash. It does not need the preceding overflow. The
[debugger trace](tsan-chain.txt) records the failure. At the time of
that check, its cause was unresolved and the extended test had no
passing ThreadSanitizer result.

The instrumented builds use GCC with `-O1 -g -fno-omit-frame-pointer`
and `-fsanitize=thread` or `-fsanitize=address`. ThreadSanitizer runs
with `TSAN_OPTIONS=halt_on_error=1:history_size=7` and ASLR disabled
using `setarch x86_64 -R`. Local builds and the isolated chain
reproducer remain in `/tmp/r-threads-work/san/` and
`/tmp/r-threads-work/validation/chain.R`.

The [26 December investigation](../2026-12-26-tsan-chain/README.md)
identified missed nonlocal jumps in the tested sanitizer runtime.
Ubuntu GCC enables `_FORTIFY_SOURCE=3` implicitly and redirects jumps
to `__longjmp_chk`, which that runtime does not intercept. Repeated
jumps fill its recorded function stack. A fresh sanitizer build with
`CPPFLAGS=-U_FORTIFY_SOURCE` passes the unchanged extended test in
both interpreted and compiled execution. The follow-up includes a
standalone C reproduction and before-and-after debugger measurements.

## Installer and packages

The Ubuntu amd64 installer contains the interpreter at `7e18ceaeef`
and is version `4.6.2-0.1.3-pre.7e18ceaeef`. Its SHA-256 is
`818f72c5137a069bc3d56b2fe11e5e841edd2cce63d46d9cc6a2250e785a4a26`.

- All 133 required native-thread checks passed against the extracted
  installer. The three optional package checks ran in the development
  suite.
- Both installed launchers passed [`distribution.R`](../../distribution.R),
  including its one-worker child and continuation. The help examples
  passed too. In a disposable offline container, rig installed, ran
  and removed the package while stock R remained the default.
- Upstream `make check-all` passed, with all 29 package checks reporting
  `Status: OK`. The tested and installed `libR.so` files had identical
  `.text` sections.
- All 2,218 comparisons in the [package replay](packages.json) matched
  stock R. All 200 warm worker calls, 120 watcher shutdown sessions and
  three additional warm tidyselect calls passed.
- All 240 package archive hashes, 29,498 installed files, three
  symlinks and 141 native library hashes verified. The replay retained
  all 1,258 packaged exports and 2,949 native registrations. The existing
  size difference in the internal `R_FunTab` remains.

The replay used the [same selected package operations](../../compatibility/probes.R)
and [26 exclusions](../../compatibility/repeat-exclusions.csv) as the
earlier study. Results describe those operations on this platform.

Matching minimal builds with threading enabled and disabled each
retained all 42 installed headers and 1,256 export names and types.
Their debug ABI reports matched the corresponding earlier builds after
normalizing source line numbers.

Raw logs, the installer and package replay are under
`/tmp/r-threads-work/validation/`. The installer is in
`dist-7e18ceaeef/output/` and the replay is in
`worker-probe-study/unified/bb17e60372/7e18ceaeef/`.
