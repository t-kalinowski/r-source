# Spending the poll window on one CPU

The polling study at `39fa304d6d` found that shortening the window
after repeated misses reduced continuous two-input map times by about
25% on one CPU. With six cores, repeated calls took longer at width
two. In the writer study, none of 34 polls on one CPU observed the
reader finishing. A thread polling on a single allowed CPU competes
with the very thread that would clear its flag.

## Trial

Compare the scheduler at `068785bb5a` with three builds changing only
`threads.c`. In all four, `options(threads = 2)` still enables two
workers and the session still coordinates maps.

| Build | Mutex | Poll policy |
| --- | --- | --- |
| control | ordinary | existing |
| adaptive | glibc adaptive | existing |
| skip | ordinary | skip on one allowed CPU |
| both | glibc adaptive | skip on one allowed CPU |

Workers inherit the creating thread's CPU affinity on Linux. The
trial samples that mask once before creating the first worker.
If `sched_getaffinity()` succeeds and `CPU_COUNT()` reports one logical
CPU, a polling thread must give up that CPU before another can answer.
The trial then goes straight to the existing checks under the mutex.
If the mask exceeds `cpu_set_t` or the query otherwise fails, the
ordinary adaptive window remains in effect.

This hint describes the initial affinity. It does not measure a CPU
quota or system load. Later changes to the caller's affinity or that
of individual workers can make it stale, including when the pool grows.
Such changes can affect waiting time. Neither the number of workers
nor eligibility to start or resume a task depends on this hint.

The poll always starts and ends with the pool mutex held. All five
sites support a zero poll window.

- A finishing worker checks for runnable work before polling. It
  either returns from its reusable stack, releases a spare and tries
  again, or enters a condition wait under the same lock.
- A session waiting for a map or future registers its wait before
  polling. It checks the progress flag under the lock before sleeping.
- A worker relinquishes reader access before parking for a session
  reply. It checks both the reply and the pause state before waiting.
- A reader waiting for an update announces itself before polling and
  rechecks the table, pause and cancellation state before sleeping.
- A writer closes new admissions and checks each existing reader under
  the lock. The reader signals completion under that lock.

## Checks and comparison

Run `single.R` under `taskset -c 3` in a fresh R process. It checks
that a width increase starts a queued task, both workers get to run
when each input needs the other and the caller can force a promise,
collect and wait for a future. Cancelling a worker then makes room
for a queued job that needs to write to a shared environment.

Use the full `map-benchmark.R` profile in both series.

- On CPU 3, use width two and the cases `identity increment future
  write_scalar write_list`.
- On CPUs 0–5, use widths zero, two and five and the cases `identity
  increment balanced future write_scalar write_list`. Width zero uses
  serial `lapply()` and the serial counterparts of futures and writes.
  The balanced callback performs the same number of additions on
  each input. At width zero it never starts the worker pool or tests
  the polling policy.

Use one OpenBLAS and one OpenMP thread. Run four rounds of fresh
processes on each CPU set, rotating the first build every two rounds.
Run each even round in the exact reverse order of the previous round.
Compare the median warm call and the two continuous loops separately.
Also report CPU use, switches and both launch orders where available.
Compare both with control, adaptive and skip in the same round.

A trial would have to improve the single-CPU case and retain the
benefit of the mutex on six cores. Calling `sched_getaffinity` and
`__sched_cpucount` adds two library references. In these builds the
91,925-byte `bcEval_loop` starts at 0x1724e0 in control and adaptive,
and 0x172500 in skip and both. A change to serial balanced arithmetic
would warrant checking code placement before attributing the timing
differences to scheduling.
