# ThreadSanitizer continuation investigation

Investigation started on 2026-12-26 from `9f906c0c7c`.
The working tree was clean. The reported failure is the chain of 4,096
continuations in `nested-depth.R`, added at `71e5ee9db8`.

## Log

- Read the [earlier validation](../2026-12-25-7e18ceaeef/validation.md#pending-threadsanitizer-investigation)
  and its [debugger trace](../2026-12-25-7e18ceaeef/tsan-chain.txt).
  The session receives `SIGSEGV` in `__tsan::FuncEntry` while servicing a
  worker's submission. A separate chain reproduced the failure without
  the preceding C stack overflow.
- The earlier builds and reproducer under `/tmp/r-threads-work/` are no
  longer present. Rebuilding outside the checkout under
  `/tmp/r-tsan-chain/` with GCC 13.3.0 on Linux x86-64.
- Preserve `nested-depth.R` as the existing public regression. First
  reproduce its failure before changing interpreter code. Investigate
  the scheduler and sanitizer call tracking, then rerun the regression
  and related tests after any fix.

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
- Rebuilding R with `CPPFLAGS=-U_FORTIFY_SOURCE` to verify that the
  unchanged continuation regression passes with intercepted jumps.
- A [debugger probe](submissions.gdb) at each `R_live_submit` entry
  [records 24 additional frames per submission](submissions-fortify.txt).
  The recorded depth is 12,920 at submission 512 and 62,072 at submission
  2,560. It then faults at the 65,536-entry boundary. In the corrected
  build, `context.o` calls `siglongjmp`.
- The fresh regular build passed `nested-depth.R` and the isolated
  4,096-continuation chain. AddressSanitizer and the corrected
  ThreadSanitizer builds, and Memcheck execution, are in progress.

## Cause

The installed ThreadSanitizer runtime misses glibc's fortified nonlocal
jumps. Every skipped function exit leaves an entry on its recorded
function stack. Repeated submissions call R's C condition interface,
which evaluates R code and can perform nonlocal jumps even on success.
Eventually the next function entry writes outside that stack.

The serial and standalone C reproductions establish that worker
scheduling is not required for this failure. Verification of the full
R build and `nested-depth.R` with the adjusted flags is still pending.
