# Nested maps and futures in R 4.6.2

These checks used Linux x86-64 and the interpreter at `7e18ceaeef`.
The [development suite](../../run.sh) passed 136 checks, including
the three optional package checks. Stock R 4.6.2 compiled both native
fixtures. The threaded build loaded those same binaries.

## Nested execution

All eight cases below passed under AddressSanitizer, ThreadSanitizer
and Memcheck. AddressSanitizer ran with leak detection disabled.
Memcheck reported zero errors in each process.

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
