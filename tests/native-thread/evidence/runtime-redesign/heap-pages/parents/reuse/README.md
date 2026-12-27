# Reusing stacks between consecutive waits

With one worker, keeping a second completed set of stacks until the
worker was ready to sleep cut the median paired drain time by 22% for
[1,000 queued parents](../README.md). Submitting the parents one at a
time took 44% less time. Both comparisons favored reuse in all 12 pairs
on this host.

A suspended parent still owns its stacks. Its child needs another set.
Previously, when both calls finished, the worker kept one set and
unmapped the other. The next child often had to map new stacks. A busy
worker can now keep both sets. Before sleeping it releases the spare
outside the pool lock and checks for work again. The rule for starting
a requested child before a competing resumption stays in effect.

## Where the cost appeared

[Ten rounds](steps.csv) repeated the queue measurement at five successive
source revisions. The drain took 32.5% longer in the median pair from
`poll` to `priority`, with higher elapsed and process CPU time in every
pair. Median system CPU time rose from 4 to 13 ms. The earlier three
steps had median elapsed ratios of 0.968, 0.994 and 0.982. Each step
also changes the linked code.

| Build | Revision | Change |
|---|---|---|
| verified | `1370f9facd` | Earlier reference |
| empty | `b6282b98c7` | Skip empty publication checks |
| options | `2f092a7fe4` | Reuse session option cells |
| poll | `c11bff728a` | Poll briefly for binding readers |
| priority | `edd2341600` | Start a requested child ahead of a competing resumption |
| apart | Trial on `priority` | Cache a spare with its pointer after the map runner |
| reuse | `e63ea09471` | Keep the spare pointer next to the first stack pointer |

## Timing without tracing

The [second series](rounds.csv) compares `priority`, `apart` and `reuse`.
The table gives separate median times and the median and unscaled
median absolute deviation of reuse / priority within rounds. CPU
includes the session and worker.

| Case | Priority | Reuse | Elapsed ratio ± MAD | Lower | CPU ratio |
|---|---:|---:|---:|---:|---:|
| Queue | 49.54 ms | 38.01 ms | 0.779 ± 0.035 | 12/12 | 0.782 |
| Nested | 82.24 ms | 45.86 ms | 0.558 ± 0.023 | 12/12 | 0.547 |
| Direct | 6.87 ms | 6.98 ms | 0.991 ± 0.057 | 7/12 | 1.000 |
| Loop | 36.93 ms | 36.53 ms | 0.965 ± 0.057 | 8/12 | 0.959 |
| Cold | 365 µs | 335 µs | 0.961 ± 0.053 | 10/12 | — |

- **Queue** times opening the gate through retrieving all 1,000 answers.
  The [additional fields](queue.patch) record system CPU time and virtual memory.
- The [serial runs](serial.R) include submission. **Nested** waits for
  each parent and its child before submitting the next parent. **Direct**
  omits the parents. **Loop** submits one parent that waits for 1,000
  successive children.
- **Cold** times the first `wait(background(identity, 0L))` before each
  serial run. Use the median of the three fresh processes per build and
  round before pairing. All four cases check answers, the caller's RNG
  state and cleanup outside timing.

In the first series, `apart` divided by `priority` gave 0.827 for queue
and 0.555 for nested. Its loop took 3.9% longer in the median pair and
was slower in 11 of 12 pairs. Against `poll`, the queue still took 4%
longer, with a ratio of 1.040 ± 0.055. The second series did not
compare `reuse` directly with `poll`. It found that `reuse` divided by
`apart` gave 0.977 for queue, 0.997 for nested and 0.962 for loop.
The differences between pointer placements were smaller than one MAD
in all five cases. We kept the two related pointers together.

## Calls without suspended parents

In two [six-round comparisons](maps.csv), median paired times for
continuous `identity` and single-future loops at widths two and five
differed by less than 3% between `reuse` and `priority`.
At width five, batches of 128 futures
took 5.8% and 2.3% longer when retaining only the last batch. With all
batches retained the direction varied. At width two, scalar writes
took 3–6% longer in the first comparison and 0.5–1.1% longer in the
second. Across both widths, scalar and list writes in the second
comparison differed by at most 3.1% from `priority`.

Use [map-benchmark.R](../../../../../map-benchmark.R) at `b38bfb9f81`
with `full identity` and then `full future batch write_scalar write_list`
in separate processes at width two, then five. Run all builds for
each group. The pair alternated `priority` and `reuse`. The trio used
the first six orders of the second series below. Reverse the group
and width order on even rounds. Take the median µs per call in each
process and phase before pairing. The table gives medians per build,
the median trial / reference ratio, its MAD and the number of pairs
with a lower trial time.

## Mappings and memory

[Separate counts](counts.csv) in the second series showed 362 and 256
additional stack allocations in the priority queue runs, and two in
each reuse run. Both peaked at three live sets. Nested went from 1,000
allocations to one in each pair, with a peak of two. Direct needed no
additional sets. Loop needed one in every run. These counts exclude
the initial gate or warm call. Every allocation had a matching release
by shutdown.

Each set reserved 21,512 KiB after page rounding, including 16 MiB for
the C stack. A worker can retain that much extra virtual address space
between calls until it sleeps. Physical memory depends on the pages
touched. Median minor faults per process fell from 18,339.5 to 16,202.5
for queue and from 25,620 to 15,634 for nested. Faults include startup
and cleanup.

| Case | Virtual MiB before / held / after GC, both builds | Peak RSS MiB, priority / reuse | RSS MiB after GC, priority / reuse |
|---|---:|---:|---:|
| Queue | 205.10 / 207.43 / 207.56 | 63.80 / 63.92 | 63.93 / 64.05 |
| Nested | 199.88 / 205.50 / 205.63 | 61.81 / 61.81 | 61.86 / 61.87 |

These are medians from Linux `/proc/self/status`. Peak readings include
startup through the end of timing. The final collection comes later.
Median peak virtual size was 263.77 MiB for queue and 263.61 MiB for
nested with either build. These process peaks can hide changes in the
number of stack mappings.

[System call traces](trace.csv) of the first series found one remaining
set after collection in every run. Tracing can change when a worker
goes to sleep. For nested, `apart` made 999 and 998 additional mappings
under tracing. The separate counter found two and one. Use the
untraced runs for timing.

## Reproduction

Use Linux x86-64, Python 3.10 or newer and the [shared build
settings](../../../../../README.md#build-and-run). We used GCC 13.3
with `-g -O2`, reference BLAS and a Core i7-8700K. Starting at
`edd2341600`, apply only the stack change in `src/main/threads.c` for
`reuse`. For `apart`, move `spare` to its own field immediately after
`runner` in `RTWorker`, retaining its `RLiveStacks *` type. Relinking
`priority` without changes reproduced the original `.text` byte for byte.

Set the lowercase build variables to absolute build directories and
`out` to a new directory name. Run from here. The [driver](compare.py)
selects each library under one launcher and checks the loaded path.

```sh
study=$PWD
rscript=$priority/bin/Rscript
mkdir "$out"
taskset -c 0-5 python3 compare.py first "$out/first" "$rscript" \
    "$poll/lib" "$priority/lib" "$apart/lib"
taskset -c 0-5 python3 compare.py second "$out/second" "$rscript" \
    "$priority/lib" "$apart/lib" "$reuse/lib"
```

Each series runs queue, nested, direct and loop in fresh processes with
one OpenMP and one OpenBLAS thread. Number the three libraries 0–2 in
argument order. Repeat the orders 012, 210, 021, 120, 102, 201 twice.
Reverse the case order on even rounds. Other work on the six CPUs
averaged 0.25 and 0.22 cores over the two series, estimated from
`/proc/stat` less process CPU time.

For counts, the [linker wrapper](wrap.c) records allocations, releases
and peak live sets on the sole worker. It reports after the worker
joins. The [build](wrap.mk) places the wrapper on a separate page and
[checks](verify.py) every original `.text` byte except the displacements
of the redirected calls. The counter runs just the first two orders.

```sh
for build in "$poll" "$priority" "$apart" "$reuse"
do
    mkdir "$build/count"
    make -C "$build/src/main" -f "$study/wrap.mk" scratch="$build/count" count
done
taskset -c 0-5 python3 compare.py first "$out/count1" "$rscript" \
    "$poll/count" "$priority/count" "$apart/count" --counts
taskset -c 0-5 python3 compare.py second "$out/count2" "$rscript" \
    "$priority/count" "$apart/count" "$reuse/count" --counts
```

For the trace, prefix the first two unwrapped rounds of the first series
with `strace -ff -ttt -qq -e trace=mmap,mprotect,munmap,openat -o PREFIX`
per R process. Count private anonymous `MAP_NORESERVE` mappings with a
one-page `PROT_NONE` guard at the base. Match releases by address and
length. The three status reads delimit the burst and the check after GC.

For the earlier five steps, number the first five builds in table order
from zero. Run [parents.R](../parents.R) with `queue 1000`, then
`map-benchmark.R` at `edd2341600` with `2 full write_scalar`, in the
same build order. Start with 01423. Reverse the entire sequence on
even rounds and add one modulo five to each digit for the next odd
round. Keep only queue results. The map harness predates the later
high-water accounting change.
