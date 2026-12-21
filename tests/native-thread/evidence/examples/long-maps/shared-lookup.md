# Can a worker fill R's lookup cache?

Yes. In `1564cc5917`, the session and workers use the same cache when a
search reaches `.GlobalEnv`. A worker can find `list` first and the next
call in the session can use that location. The reverse also works.

In the [original experiment](lookup.md) the worker could only read a
flag that the session set. A benchmark that called `lapply()` first
made that experiment look faster. Here we tested both orders explicitly.
The baseline is `bd8c3c0f12` throughout.

| First to look up `list` | Before, one | Before, five | Shared, one | Shared, five |
| --- | ---: | ---: | ---: | ---: |
| Worker | 223.48 ms | 49.95 ms | 169.37 ms | 38.40 ms |
| Session | 222.92 ms | 49.90 ms | 169.42 ms | 38.39 ms |

Each map built and indexed 983,040 lists. We started the pool before
timing. For the worker-first case we masked `list` and removed that
binding before the map. For the other case we called `list()` in the
session first. Each row reports [median elapsed times](shared-lookup.csv).
With five workers the new build took about 23% less time in both
orders. It was faster in every paired observation.

A separate instrumented run traced both directions for `list` and for
a variable. It also confirmed that after we removed a mask and collected
garbage, a worker found base `list` again and the session used its entry.

## How much does this help as workers are added?

We repeated the worker-first measurement in a separate series with a
serial baseline. The last two columns compare within the new build.
One worker runs the whole loop as a single input. Two through five
workers take individual inputs from the same 60-element vector.

| Execution | Before | Shared | vs session | vs one worker |
| --- | ---: | ---: | ---: | ---: |
| Session | 168.86 ms | 166.62 ms | 1.00× | — |
| One worker | 222.80 ms | 169.70 ms | 0.98× | 1.00× |
| 2 workers | 115.92 ms | 88.03 ms | 1.89× | 1.93× |
| 3 workers | 79.47 ms | 60.57 ms | 2.75× | 2.80× |
| 4 workers | 60.40 ms | 46.59 ms | 3.58× | 3.64× |
| 5 workers | 50.12 ms | 38.42 ms | 4.34× | 4.42× |

The session uses `lapply()`. Setting `options(threads = 1)` would also
run `mtlapply()` in the session, so we used a single nested `lapply()`
in a five-worker pool for the one-worker control. Timing includes
submission and collection. We verified every answer.

### Where did the last five milliseconds go?

Perfect scaling from the session would give 33.32 ms. We measured
38.42 ms. We used the process CPU clock minus the caller's CPU
clock to estimate the work done on the other threads. Dividing their
190.49 ms of CPU time by elapsed time gives 4.96 busy cores.
The session used 0.09 ms of CPU time, some of which can overlap with
the workers.

| Contribution to elapsed time | ms |
| --- | ---: |
| Session time divided by five | 33.32 |
| Difference between one worker's CPU time and the session time, divided by five | 0.60 |
| Extra CPU time with five workers compared with one, divided by five | 4.18 |
| Time with fewer than five busy cores, expressed as lost wall time | 0.33 |

These are differences of medians, rounded independently. Most of the gap
comes from the same work taking more CPU time with five cores busy.
They cannot distinguish clock speed, cache traffic and other costs
inside the loop. The [independent stock R processes](../README.md#why-isnt-speedup-linear)
also took longer per core when run together.

## Does it help every lookup?

We measured three loops with their serial references run first. The
free variable was an ordinary number used in addition. The bootstrap
sampled 272 values with replacement 2,000 times, using `set.seed(i)`
for replicate `i`.

| Work | Session before | After | One before | After | Five before | After |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Build lists | 165.90 ms | 163.51 ms | 221.12 ms | 169.77 ms | 49.54 ms | 38.47 ms |
| Read a free variable | 69.61 ms | 66.16 ms | 44.91 ms | 44.52 ms | 9.93 ms | 9.79 ms |
| Bootstrap | 40.05 ms | 39.79 ms | 40.55 ms | 39.24 ms | 9.84 ms | 9.56 ms |

The old worker found a number in `.GlobalEnv` in the first frame.
Finding `list` required walking through the attached packages to base.
That difference matters when interpreting speedups. A change in the
session's own time changes the ratio even if the parallel time stays
the same.

## Which part still costs instructions?

For 61,440 iterations of the list loop, the session went from 132.58 to
133.20 million instructions. One worker including the caller went from
184.36 to 146.91 million, reducing the gap from 51.78 to 13.71 million.
The [process counts](shared-lookup-instructions.csv) include submission,
all workers and collection. A single `background()` call with an immediate
`wait()` also got cheaper, from 206.00 to 169.88 million instructions.

A compiled `list()` still looks up the visible function, checks the
current base binding and fetches the builtin. The single-worker run
entered `R_live_lookup` 184,507 times. Only three calls reached
`R_live_search_binding` and one searched the global path. Most
of the remaining difference is in those
local checks. Moving the code that sends a request out of line saved
about 0.18 million instructions. Omitting the per-read pause and
cancellation checks saved 2.40 million and could delay both. We kept
the checks.

Each five-worker list map performed 2,949,305 operations on shared
data and sent zero requests to the session. A separate job reading
a variable 2,000 times made 2,002 shared operations. We counted zero
session requests with an immediate `wait()` and 2,002 when the caller
kept running `while (!resolved(job)) thread_poll()`. The cache shortens
a search. The [rules for reading while the session is active](../../../../../doc/native-thread-effects.md#reading-a-shared-binding)
still apply.

## What is shared?

The first binding visible from `.GlobalEnv` is either a cell tagged
with the symbol or, for base, the symbol itself. One atomic pointer
stores the location. This avoids allocating on the session heap,
resizing a shared hash table or changing a symbol header on a miss.
A collision evicts an entry. The reader checks the symbol and searches
again on a mismatch. There are 16,384 slots, or 128 KiB on x86-64.
The session collector traces them as roots.

Local bindings still take precedence. A read uses the current value
at the recorded location. A function call can continue past a
non-function. Frame-only reads stay in the requested frame. The public
[lookup tests](../../../live-lookup.R) cover masking, assignment,
removal, attach and detach, collection and 32,768 names.

## Method

We used the same six-core i7-8700K and Linux x86-64 Ubuntu 24.04
package tree as in the [earlier comparison](lookup.md#reproduction-notes).
The executable section of each profiled `libR` matched its installer.
The [list function](sustained.md#why-is-the-list-loop-slower-even-on-one-worker)
ran 16,384 iterations per input for elapsed times and 1,024 for
Callgrind 3.22.0. Only instruction counting used
`MALLOC_MMAP_THRESHOLD_=1`. The future ran the same total number
of iterations in a single call.

Each time is the median of four measured rounds in each of four fresh
sessions per series and build. We excluded warmup, rotated execution
order and ran the baseline first in sessions one and four. The CSV
contains the quartiles, the median percentage change across matching
rounds and sessions, and CPU times for the timing and width series.
In the width series zero denotes the session.
