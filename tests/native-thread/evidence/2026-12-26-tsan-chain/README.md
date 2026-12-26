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

No cause has been established yet.
