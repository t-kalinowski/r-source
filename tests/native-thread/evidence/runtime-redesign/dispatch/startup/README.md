# Initializing the worker evaluator

Indexing concurrent primitives reduced median paired time for evaluator
setup by 43–45% across two series on this host. The reductions ranged
from 4.6% to 24.9% for the first public calls.

The [pool flag comparison](../../shared-writes/progress/README.md#first-use)
showed higher median first-map times in two series. All three ways of starting
the pool below call `R_live_init_evaluator()` before creating any worker.
This includes `thread_event_fd()`, which submits no work. Changing when a
new worker starts polling cannot reduce time spent in this routine.

## Four builds

| Build | Change |
|---|---|
| Base | `6fe9b4230a` |
| Control | `2e337d189e`, with release stores for pool flags |
| Grouped | [Patch to control](grouped.patch) sharing the classification of adjacent entries with the same C function |
| Table | `5d77c48ae6`, with a temporary index of concurrent functions |

The control selects a worker entry for each of 784 primitives. After
checking the host and unsupported operations it searches a list of 275
functions that can run concurrently. Grouping reduces 784 passes through
the classification code to 507. The table replaces just the last search
with a temporary index of 551 function pointers. Both trials still check
the operation codes of primitives sharing a C function.

## First calls

We timed `thread_event_fd()`, `wait(background(identity, 42L))` and
`mtlapply(1:2, identity)`. Each call includes creating the workers.
Times are medians in microseconds across 48 fresh processes per cell.
We computed **table / control** within each round. The ratio column
gives the median with the first and third quartiles in parentheses.
The last column counts rounds in which the table took less time.

| Series | First call | Workers | Base | Control | Grouped | Table | Ratio (quartiles) | Lower |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| Initial | Event descriptor | 2 | 331.5 | 375.2 | 358.1 | 255.3 | 0.751 (0.568–0.842) | 41/48 |
| Initial | Event descriptor | 5 | 428.1 | 480.4 | 457.3 | 348.9 | 0.814 (0.648–0.905) | 40/48 |
| Initial | Submit and wait | 2 | 500.6 | 529.6 | 521.8 | 460.1 | 0.843 (0.746–1.038) | 35/48 |
| Initial | Submit and wait | 5 | 599.4 | 619.3 | 611.3 | 551.6 | 0.890 (0.778–1.053) | 32/48 |
| Initial | Two identities | 2 | 369.9 | 414.8 | 396.3 | 348.7 | 0.865 (0.780–0.953) | 39/48 |
| Initial | Two identities | 5 | 502.7 | 465.8 | 463.2 | 447.6 | 0.954 (0.852–1.094) | 29/48 |
| Repeat | Event descriptor | 2 | 289.4 | 266.4 | 316.1 | 235.8 | 0.820 (0.732–0.953) | 37/48 |
| Repeat | Event descriptor | 5 | 350.2 | 394.6 | 366.0 | 379.3 | 0.889 (0.771–1.092) | 33/48 |
| Repeat | Submit and wait | 2 | 446.7 | 455.0 | 434.8 | 411.0 | 0.884 (0.713–1.018) | 32/48 |
| Repeat | Submit and wait | 5 | 559.9 | 602.0 | 561.6 | 483.3 | 0.887 (0.689–1.075) | 34/48 |

The table had lower paired medians than control in either execution
order for all ten rows. The middle half of the ratios still included
one for all four submit-and-wait comparisons.

Grouping alone gave mixed results. Its paired ratios against control
for first maps were 0.954 at two workers and 1.026 at five. In this
series the first five-worker map also took less time in control than
base in 27 of 48 rounds, reversing the direction of the earlier series.

The index lasts only during initialization. At both widths, the
middle half of the table / control ratios included one for every
subsequent map phase. The continuous runs made 1,562 calls each and
recorded no automatic collections.

## Timing the initializer

| Series | Base | Control | Grouped | Table | Ratio (quartiles) | Lower |
|---|---:|---:|---:|---:|---:|---:|
| Initial | 162.8 | 200.5 | 181.9 | 110.8 | 0.553 (0.510–0.650) | 47/48 |
| Repeat | 105.2 | 142.6 | 120.8 | 81.6 | 0.570 (0.517–0.628) | 47/48 |

The wrapper times `R_live_init_evaluator()` during the first two-worker
map. This includes setting up C handlers and bytecode dispatch. We timed
the public calls above separately, with no wrapper. Host load differed
between series, so subtracting their medians does not isolate other
startup costs.

The source of this routine is identical in base and control. Its offset
in `libR.so` changed from `0x2a33e0` to `0x2a33f0`. The comparison that
starts the concurrent list scan moved from `0x2a348f` to `0x2a349f`,
where its three bytes straddle a 32-byte boundary. The median paired
control / base ratios here were 1.243 and 1.292. The timings show a
difference before workers start but do not identify its cause.

## Reproduction

Use four completed Linux `--enable-R-shlib` builds with the
[same settings](../../shared-writes/README.md#reproduction).
Before building grouped, apply `grouped.patch` with `git apply`
in a separate checkout of control. The measurements used the same
launcher, standard packages and BLAS, changing only `libR.so`. From
the root of this checkout, set `build` to the selected build directory,
`Rscript` to the common launcher and `width` to 2 or 5.

```sh
set -e
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
study=$PWD/tests/native-thread/evidence/runtime-redesign/dispatch/startup
export R_LD_LIBRARY_PATH="$build/lib:/usr/local/lib"
taskset -c 0-5 "$Rscript" --vanilla "$study/first.R" "$width" event
taskset -c 0-5 "$Rscript" --vanilla "$study/first.R" "$width" future
taskset -c 0-5 "$Rscript" --vanilla tests/native-thread/map-benchmark.R \
  "$width" quick identity
```

For the initializer series only, build one temporary library per build.
The [makefile](wrap.mk) appends the [wrapper](wrap.c) after the usual
link inputs and checks that the disassembly of `R_live_init_evaluator()`
matches the ordinary library, including instruction bytes and addresses.

The four measured builds used the default linker layout in `1eb3c2ebf6`.
On `1370f9facd` the wrapper crossed a page boundary and moved data
addresses by one page. The [GNU ld script](wrap.ld) now places the wrapper
and its constants on a separate executable page after the usual sections.
We verified the same initializer bytes and addresses on all four builds
with this layout. If the comparison fails, do not use the timings.

```sh
scratch=$(mktemp -d)
make -C "$build/src/main" -o Makefile -f "$study/wrap.mk" scratch="$scratch" wrap
R_LD_LIBRARY_PATH="$scratch:$build/lib:/usr/local/lib" \
  taskset -c 0-5 "$Rscript" --vanilla "$study/init.R"
```

Record `init_us` from standard error. The wrapper prints after the timed
interval, while the outer call is still running.

Run a separate series for each of the following groups.

1. [Initializer](init.R) at width two.
2. [Event descriptor, then submit and wait](first.R), each at widths
   two then five.
3. [Identity map](../../../../map-benchmark.R) at widths two then five.

Run 48 rounds per series. At each width run base, control, grouped and
table in that order. Reverse the entire sequence on even rounds. Rotate
the starting build forward one place after each pair of rounds. Repeat
the first two series.

- [Calls](calls.csv) and [maps](maps.csv) list processes in execution
  order within each series. Map times are per-call medians for each
  phase. CPU milliseconds cover the entire sample. `idle_quiet_ms`
  measures CPU time during the 100 ms idle interval.
- [Pairs](paired.csv) include unscaled median absolute deviations,
  inclusive quartiles of the paired ratios, counts of lower and equal
  times and medians by execution order. `change_first` uses the 24 rounds
  where the changed build ran before its reference.
- [Host measurements](host.csv) estimate CPU use by other processes
  from Linux counters. `other` covers the event and future processes.
  Other tasks used 3.502 and 3.365 of the six selected CPUs in the
  initializer series, 3.001 and 2.995 in the event and future series
  and 1.163 in the map series. Only the public calls have per-process
  load estimates. Pressure measures the fraction of wall time with
  runnable tasks waiting for a CPU.
## Failed registration and retry

A failed first submission must release the notification pipe and any
input-handler allocation. With file connections using descriptors above
the range accepted by `select()`, the previous runtime leaked two pipe
ends per rejected call. The public [failure check](failure.R) first
rejects `thread_event_fd()` and `background()`, then closes the file
connections and successfully starts a pool in the same process.

Run this additional check in a fresh Linux process with glibc and a
descriptor limit above 1,030. It is separate from the regular test
runner because Linux also supports a hard descriptor limit of 1,024.

```sh
ulimit -Sn 2048
LC_ALL=C "$BUILD/bin/Rscript" --vanilla --max-connections=1200 \
    tests/native-thread/evidence/runtime-redesign/dispatch/startup/failure.R
```

Before the change, the pipe-end counts were 0, 2 and 4 and the final
assertion failed. The corrected runtime leaves the counts at 0, 0 and 0.
The descriptor range check now runs before allocating an input handler.
Pool startup keeps the pipe local until both registrations succeed and
closes it on an R unwind. The child after `fork()` uses the same removal
and close operation for its inherited pipe.
