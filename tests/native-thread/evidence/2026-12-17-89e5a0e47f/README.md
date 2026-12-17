# Releasing queued R calls

Each direct job at `89e5a0e47f` preserved a vector of references until
publication. R added these vectors to the front of its preserved list.
Releasing the oldest job first meant walking past every newer job.
The change under test traces the call, result box, predecessor box and
dots during the existing visit to active jobs in
[memory.c](../../../../src/main/memory.c).

## Cancellation

The [driver](measure.R) occupies the only worker with a status loop.
It queues calls to `background(identity, i)` and checks that both ends
of the queue are still waiting. The timed region cancels each queued
job. The order alternates between samples. All cancellations succeeded
and only the blocker remained pending. Each run ended with zero live
tasks after collection and polling.

Median elapsed milliseconds for ten observations per cell follow.
The hash control runs the original library with `R_HASH_PRECIOUS=1`,
which changes the implementation of `R_PreserveObject()` in R.

| Jobs | Before, oldest first | Before, newest first | Hash, oldest first | Hash, newest first | After, oldest first | After, newest first |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,024 | 8 | 3 | 3 | 3 | 3 | 4 |
| 2,048 | 28 | 7 | 7 | 7 | 6 | 6 |
| 4,096 | 126.5 | 14 | 14 | 13 | 13 | 13 |
| 8,192 | 489 | 26.5 | 29 | 27 | 26 | 26 |

At 8,192 jobs, the difference between the two cancellation orders
disappeared with direct tracing. The control also reduced the
difference. Neither timed region includes submission or the explicit
collection before cancellation.

## Reproduction

The [machine and build options](../2026-12-17-d7bfd60af1/README.md)
match the earlier measurements. Only `libR.so` differed between the two
builds. Each CSV holds five repetitions in one fresh process after a
100-job warmup. The `reverse` column is 0 for oldest first and 1 for
newest first. Times use `proc.time()` in milliseconds.

Set `before` and `after` to the two build directories and `out` to an
empty directory. From the directory containing the driver, run

```sh
set -e
unset R_HASH_PRECIOUS
measure() {
    "$1/bin/R" --vanilla -s -f measure.R --args "$out/$2.csv"
}
measure "$before" before-1
R_HASH_PRECIOUS=1 measure "$before" hash-1
measure "$after" after-1
measure "$after" after-2
R_HASH_PRECIOUS=1 measure "$before" hash-2
measure "$before" before-2
```
