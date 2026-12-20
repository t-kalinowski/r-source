# Can a worker have its next input ready?

Yes. A worker can take a pending input from a busy worker once the queue
is empty. This worked in the prototype. On the 200-resample bootstrap it
saved no measurable time. The existing shared counter remains the simplest
of the four schedules we tried.

The pool already persists. On Linux we recorded thread IDs and start times
in `/proc/self/task`. The same five workers survived 1,000 further maps,
a one-second pause, a change from five workers to two and back, and a
future. The pool reuses the protection and bytecode stacks. Each runner
starts a fresh evaluation and can process many inputs before it returns.
A parked worker still needs to wake up.

## Who owns the next input?

```text
                              No unassigned inputs left

A    evaluating 1 ────────────────────────────────────────►
     ready slot [4] ──┐
                       └── B claims 4, leaving A's slot empty
B    evaluating 2 ──► evaluating 3 ──► evaluating 4
```

A worker can use an out-of-date hint to choose which slot to try.
The owner and the thief use an atomic exchange to take the index. Only
the winner evaluates the R call. Doing the work twice and discarding a
result could issue two warnings or perform a shared write twice.

We held input 1 open until all three other inputs ran. Private reservations
stalled this test. With stealable reservations, the second runner took
input 3 or 4 from the first runner in all 24 trials of each slot design.
Other checks covered one worker occupied by a future, one warning per input,
named results, errors and reuse after cancellation.

## Four ways to distribute a map

- **Counter** (`cursor`). Each worker takes one input with a relaxed
  atomic increment. The pool mutex stays out of the input loop.
- **Worker refill** (`reserve`). Each runner starts with a pending index.
  It draws a replacement from the counter and swaps it for the current
  index before evaluating the call. Idle runners can steal pending indices
  when the counter runs out.
- **Caller refill** (`feed`). The waiting session fills empty slots as
  workers consume them. It polls until the last input is assigned, the
  session has work to do, or the 90 ms polling budget expires. Workers
  then draw any remaining inputs themselves and can steal pending indices.
- **Separate counters** (`stripe`). With five runners, the first starts
  at 1 and advances to 6, 11 and so on. The others start at 2 through 5.
  Each runner has its own counter on a separate cache line. After exhausting
  its sequence it can take individual inputs from another sequence.

The table shows the median elapsed time in milliseconds for a second
call after a map of the same size. The first four rows each cover 120 paired
observations per policy. The other rows cover 36 to 96 pairs. The session and its
workers used six physical cores on an Intel Core i7-8700K.

| Input | Workers | Counter | Worker refill | Caller refill | Separate counters |
| --- | ---: | ---: | ---: | ---: | ---: |
| 200 resamples | 2 | 2.258 | 2.263 | 2.306 | 2.261 |
| 200 resamples | 3 | 1.597 | 1.600 | 1.609 | 1.600 |
| 200 resamples | 4 | 1.259 | 1.259 | 1.289 | 1.257 |
| 200 resamples | 5 | 1.079 | 1.078 | 1.082 | 1.079 |
| 2,000 resamples | 5 | 9.254 | 9.240 | 9.361 | 9.231 |
| 200 larger resamples | 5 | 28.290 | 28.293 | 28.477 | 28.275 |
| Estimate π | 5 | 31.095 | 31.040 | 31.154 | 31.031 |
| 20,000 increments | 5 | 2.709 | 2.738 | 2.776 | 2.672 |

On the five-worker bootstrap, caller refill increased the session thread's
CPU time from 51 to 982 µs. The paired change in process CPU time was +19.9%.
In a separate [trace](claims.csv), one of 60,000 inputs moved from a busy
worker's slot. No worker saw an empty slot before taking a subsequent
refill on this workload. Having the index ready did little for throughput.

When we placed a long call every 20 inputs, the same design recorded 352
steals in 96 maps. The separate counters needed 18,584 steals because all
the long calls started in one sequence. For the example that passes a
shared argument, forcing the argument brought the session back to R early.
The workers pulled 114,241 of 115,200 inputs themselves. With the constant
in the function body instead, caller refill ran throughout. Median times
for long calls first were 8.957 ms with the counter and 9.019 ms with
caller refill. Each comparison uses the same function on both sides.

## Does staying awake help?

To separate dispatch from waking the caller, we kept the counter and had
the caller poll until approximately one input per worker remained to claim.
Forty consecutive maps of 200 increments took 3.052 ms with the regular
counter, 2.833 ms with caller refill and 2.836 ms with polling alone.
Polling reproduced the gain without assigning any inputs.

A separate experiment kept workers active for up to 200 µs after each
map. An isolated bootstrap cost 19% more CPU time. We also tried waiting
only when a map arrived within 100 µs of the last return. In this version
(`recent`), workers stayed active for up to 128 µs after a repeat and the
caller polled for up to 150 µs if the preceding map took less than 250 µs.

| Five workers | Counter | Recent calls | Paired time change | Paired CPU change |
| --- | ---: | ---: | ---: | ---: |
| One bootstrap | 1.191 ms | 1.189 ms | −0.5% | −0.1% |
| 20 bootstraps | 20.767 ms | 19.966 ms | −3.5% | +5.4% |
| 40 maps of 200 increments | 3.107 ms | 2.058 ms | −34.1% | +47.9% |
| 5 maps of 20,000 increments | 13.331 ms | 13.408 ms | +0.7% | +4.9% |

These limits were experimental. They trade CPU time for responsiveness
on short bursts. The fork still parks idle workers.

## Reading the measurements

The [timings](dispatch.csv) come from disposable builds of `bd8c3c0f12`
on Linux x86-64. Each series ran in three fresh sessions with single-threaded
BLAS and OpenMP, using CPUs 0–5. A warmup block preceded each case.
Within each block the policies ran in a balanced order. Every result was
checked against `lapply()`. Compare policies within the same series.

- `ready-main` and `ready-width` compare the four schedules. `awake-recheck`
  adds polling alone (`hold`) and uses the literal constant in the uneven
  and periodic workloads. `awake-wake` tests a 150 µs caller wait (`short`),
  a 200 µs worker wait (`warm`) and both. `after_gc` and `repeat` identify
  the first and second calls. CPU measurements for these calls stop at return.
- `awake-burst`, `awake-width` and `awake-production` measure groups of calls.
  The production control uses the unmodified fork and includes a serial
  `lapply()` baseline. `pulse-pulse` and `pulse-width` test the recent-call
  policy and worker waits of 64, 128 and 200 µs after quick resubmissions.
  In these series, the process CPU measurement includes a 2 ms observation
  period after each group to count any remaining worker activity. Elapsed
  time excludes that period. Each isolated measurement contains one call.
- `n` counts inputs per map. `maps` counts calls per measurement. Times
  in microseconds are medians except for `p90_us`, the 90th percentile
  of elapsed time. Percentages compare each observation with the counter
  in its own block. `p25_pct` and `p75_pct` describe the middle half of
  the elapsed time changes. Negative changes mean less time.
- In the trace, `n` totals inputs across all maps. `remote` counts inputs
  taken from another slot or sequence. `late` counts refills consumed after
  observing an empty slot. `pulled` counts inputs drawn directly after
  the caller stops feeding slots. `with_remote` and `with_request` count
  maps that had at least one transfer or session request, respectively.
