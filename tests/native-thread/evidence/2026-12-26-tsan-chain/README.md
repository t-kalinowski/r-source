# ThreadSanitizer continuation investigation

The tested Ubuntu compiler implicitly redirects R's nonlocal jumps to
`__longjmp_chk`, which its ThreadSanitizer runtime does not intercept.
The recorded function stack fills and faults. A fresh sanitizer build
with `CPPFLAGS=-U_FORTIFY_SOURCE` passes the original 4,096-continuation
regression.

Investigation started on 2026-12-26 from `9f906c0c7c`.
The working tree was clean. The reported failure is the chain of 4,096
continuations in `nested-depth.R`, added at `71e5ee9db8`.

## Log

- Read the [earlier validation](../2026-12-25-7e18ceaeef/validation.md#pending-threadsanitizer-investigation)
  and its [debugger trace](../2026-12-25-7e18ceaeef/tsan-chain.txt).
  The session receives `SIGSEGV` in `__tsan::FuncEntry` while servicing a
  worker's submission. A separate chain reproduced the failure without
  the preceding C stack overflow.
- The earlier builds and reproducer under `/tmp/r-threads-work/` were no
  longer present. Started fresh builds outside the checkout under
  `/tmp/r-tsan-chain/` with GCC 13.3.0 on Linux x86-64. Kept
  `nested-depth.R` as the existing public regression.
- The first ThreadSanitizer build crashed while byte-compiling package
  `compiler`. Its partially built base library can still run with
  `R_DEFAULT_PACKAGES=NULL R_ENABLE_JIT=0`.
- Reproduced the isolated [chain](chain.R) with 4,096 continuations and
  [100,000 serial returns](returns.R) under those settings. Both fail
  in `__tsan::FuncEntry`. The debugger shows the session's
  `shadow_stack_pos - shadow_stack` and
  `shadow_stack_end - shadow_stack` both equal to 65,536.
  See [chain trace](chain-crash.txt) and [serial trace](returns-crash.txt).
- GCC's built-in specifications enable `_FORTIFY_SOURCE=3` at `-O1`
  on this Ubuntu installation, even though the flags in the original
  report do not mention it. The generated `context.o` calls
  `__longjmp_chk` instead of `siglongjmp`. The installed `libtsan2`
  is `14.2.0-4ubuntu2~24.04.2` and has no `__longjmp_chk` interceptor.
  Its source in the matching Ubuntu `gcc-14-source` package intercepts
  `longjmp` and `siglongjmp` and uses those interceptors to unwind the
  recorded function stack.
- Reduced the failure to [a standalone C program](longjmp.c) using
  `sigsetjmp` and `siglongjmp`, with no R or worker threads. With
  `_FORTIFY_SOURCE=3` it crashes in the same instruction. With
  `-U_FORTIFY_SOURCE` it completes all 1,000,000 jumps. The
  [C trace](longjmp-crash.txt) shows that its recorded stack passed its
  65,536-entry allocation before faulting in an unmapped page.
- Started rebuilding R with `CPPFLAGS=-U_FORTIFY_SOURCE` to verify that the
  unchanged continuation regression passes with intercepted jumps.
- A [debugger probe](submissions.gdb) at each `R_live_submit` entry
  [records 24 additional frames per submission](submissions-fortify.txt).
  The recorded depth is 12,920 at submission 512 and 62,072 at submission
  2,560. It then faults at the 65,536-entry boundary. In the corrected
  build, `context.o` calls `siglongjmp`.
- The fresh regular build passed `nested-depth.R` and the isolated
  4,096-continuation chain while the sanitizer builds and Memcheck
  execution continued.
- Memcheck 3.22.0 passed the unchanged `nested-depth.R`, including both
  interpreted and compiled runs, with zero errors and no suppressions.
- The corrected ThreadSanitizer build passed the unchanged
  `nested-depth.R` and the isolated 4,096-continuation chain. The same
  debugger probe [records a constant depth of 69](submissions-plain.txt)
  from the first submission through submission 4,096. AddressSanitizer
  also passed `nested-depth.R`. These initial sanitizer runs use
  `R_DEFAULT_PACKAGES=NULL` while the remaining base packages build.
- The AddressSanitizer build was interrupted by `SIGTERM` during
  byte-compilation of `stats`. Moved its incomplete `stats.rdb` aside
  and resumed the build.
- Copied the completed base and compiler R libraries from the corrected
  build into the initial failing build so both could run the original
  `nested-depth.R`. That test [still fails](nested-depth-fortify.log)
  with `SIGSEGV`, exit code 139. Both commands use
  `R_DEFAULT_PACKAGES=NULL`. The SHA-256 of the failing `libR.so`
  remained
  `41eaa70e879263af2f9d692aaf2a3cf271d61dad24cda865ab17a55198ea83e5`.
- Both build processes were later interrupted by `SIGTERM`. Resumed
  them in separate process groups, moving the incomplete `tools.rdb`
  aside before rebuilding that package. The AddressSanitizer build
  then completed with exit code zero and no incomplete package
  databases. It passed `nested-depth.R` and the isolated chain again
  with the default package startup.
- The regular native-thread suite passed all 132 standalone checks,
  then timed out in `interrupt_callback`. Its detached shell launcher
  inherited `SIGINT` as ignored. R preserves that disposition on
  startup, and the callback never caught the driver's signal.
  Confirmed the inherited disposition in Python and restarted the suite
  through `env --default-signal=INT,QUIT`. No test or timeout changed.
- The corrected regular-suite invocation passed all 133 required
  checks and two available optional package checks, including every
  lifecycle case. See [suite output](normal-suite.log) and
  [lifecycle output](normal-lifecycle.log). The optional `library.R`
  check requires recommended packages absent from this minimal build.
- All corrected ThreadSanitizer base packages completed. Started the
  full suite through the same launcher with signal defaults restored,
  using the existing timeouts and the same stock-built fixtures, while
  the build finished its documentation and vignettes separately.
- The corrected ThreadSanitizer build then completed with exit code
  zero. All package databases have their matching index files. The
  full regression suite uses
  `TSAN_OPTIONS=halt_on_error=1:history_size=7` and ASLR disabled.
- The corrected ThreadSanitizer suite passed all 133 required checks
  and both available optional package checks. Its 135 check names
  match the regular run exactly. No sanitizer reports appear in its
  case logs. See [suite output](tsan-suite.log) and
  [lifecycle output](tsan-lifecycle.log). The unchanged `nested-depth.R`
  passed again with the default package startup.
- The serial reproduction also [completed all 100,000 returns](returns-plain.log)
  with the corrected interpreter and JIT disabled, matching the settings
  of the original failing serial run.

## Cause

The installed ThreadSanitizer runtime misses glibc's fortified nonlocal
jumps. Every skipped function exit leaves an entry on its recorded
function stack. Eventually the next function entry writes outside
that stack.

[R_live_resolve](../../../../src/main/envir.c) wraps each worker
submission in `R_tryCatchError`. That C interface evaluates R's
[`tryCatch`](../../../../src/library/base/R/conditions.R), whose
`doTryCatch(return(expr), ...)` call exits its enclosing helper on
success. Successful submissions therefore also exercise nonlocal
jumps. This explains why the session accumulates recorded frames while
the worker creates its chain, before the chain finishes executing.

The installed AddressSanitizer runtime exports an `__longjmp_chk`
interceptor. The [symbol comparison](interceptors.txt) shows that
difference from ThreadSanitizer. Its build passes the regression with
the compiler's default `_FORTIFY_SOURCE` setting.

The serial and standalone C reproductions establish that worker
scheduling is not required for this failure. Adding
`CPPFLAGS=-U_FORTIFY_SOURCE` restores interception and passes the
original continuation regression. No interpreter or test changes are
needed for that regression.

## Validation

The original `nested-depth.R` passes in all four configurations. Each
execution checks recovery after C stack overflow, the 4,096-continuation
chain, and release of every task, with both interpreted and compiled
functions.

| Configuration | Result |
| --- | --- |
| Regular GCC build | [Passed](normal-nested-depth.log) |
| AddressSanitizer, `detect_leaks=0` | [Passed](asan-nested-depth.log) |
| ThreadSanitizer, `CPPFLAGS=-U_FORTIFY_SOURCE` | [Passed](tsan-nested-depth.log) |
| Memcheck, `--leak-check=no --error-exitcode=42` | [Zero errors](memcheck-nested-depth.log) |

Both sanitizer builds completed with exit code zero. The
[regular suite](normal-suite.log) and
[ThreadSanitizer suite](tsan-suite.log) each passed the same 135 checks,
including the 133 required checks and the optional `packages.R` and
`live-packages.R`. The ThreadSanitizer run produced no sanitizer
reports. Both fixtures were built by stock R 4.6.2 and loaded unchanged.
The `library.R` package set was unavailable in these minimal builds.

## Reproduce

Run from the repository root. The earlier failing R build uses the
flags in the [25 December report](../2026-12-25-7e18ceaeef/validation.md#pending-threadsanitizer-investigation).
The [ThreadSanitizer build instructions](../../README.md#threadsanitizer)
add `CPPFLAGS=-U_FORTIFY_SOURCE` in a fresh directory. Both builds
disable ASLR using `setarch x86_64 -R` and use
`TSAN_OPTIONS=halt_on_error=1:history_size=7`.

The full suite uses stock R to compile its fixtures. The signal reset
also permits this command to run from a detached shell.

```sh
TSAN_OPTIONS=halt_on_error=1:history_size=7 \
  OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 \
  env --default-signal=INT,QUIT setarch x86_64 -R \
  tests/native-thread/run.sh /tmp/r-tsan-chain/tsan-no-fortify/bin/R \
  /opt/R/4.6.2/bin/R /tmp/r-tsan-chain/results/tsan-suite
```

The standalone C reproduction uses the installed GCC and sanitizer
runtime directly. Its fortified build fails with exit code 66 and a
ThreadSanitizer fatal signal report. Its second build completes
1,000,000 jumps with exit code zero.

```sh
study=$PWD/tests/native-thread/evidence/2026-12-26-tsan-chain
gcc -O1 -g -fno-omit-frame-pointer -fsanitize=thread \
  -D_FORTIFY_SOURCE=3 "$study/longjmp.c" -o /tmp/longjmp-fortify
gcc -O1 -g -fno-omit-frame-pointer -fsanitize=thread \
  -U_FORTIFY_SOURCE "$study/longjmp.c" -o /tmp/longjmp-plain
TSAN_OPTIONS=halt_on_error=1:history_size=7 setarch x86_64 -R \
  /tmp/longjmp-fortify
TSAN_OPTIONS=halt_on_error=1:history_size=7 setarch x86_64 -R \
  /tmp/longjmp-plain
```

The partial failing R build can run the isolated chain and serial
reproduction without loading package `compiler`.

```sh
R_DEFAULT_PACKAGES=NULL R_ENABLE_JIT=0 \
  TSAN_OPTIONS=halt_on_error=1:history_size=7 setarch x86_64 -R \
  /tmp/r-tsan-chain/tsan/bin/R --vanilla --slave \
  -f "$study/chain.R" --args 4096
R_DEFAULT_PACKAGES=NULL R_ENABLE_JIT=0 \
  TSAN_OPTIONS=halt_on_error=1:history_size=7 setarch x86_64 -R \
  /tmp/r-tsan-chain/tsan/bin/R --vanilla --slave -f "$study/returns.R"
```

To capture the failure, add
`-d "gdb -batch -x $study/crash.gdb"` to the R command. The separate
`submissions.gdb` script records stack depth at submission boundaries.
These scripts stop at internal functions for diagnosis. The R
reproductions use the public API.

Raw build and execution logs remain in `/tmp/r-tsan-chain/`. The
tracked traces preserve the failing cases independently of those
temporary directories. The installed glibc is
`2.39-0ubuntu8.14`. The SHA-256 of the tested
`/usr/lib/x86_64-linux-gnu/libtsan.so.2.0.0` is
`be955645da21c06e8a54c5eb835e389b2dc9b9dc431c5b29a066f3a9efe94556`.
The corrected `tsan-no-fortify/lib/libR.so` has SHA-256
`b86d83e927283d1e1d471ea0ae98f4ed58dfa4c5bebcd6cbb1df6a8c664a03fc`.
It imports `siglongjmp` and `__tsan_func_entry`, and has no
`__longjmp_chk` import.
