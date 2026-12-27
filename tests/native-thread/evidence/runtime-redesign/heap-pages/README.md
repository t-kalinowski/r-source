# Worker page allocation

The ownership lookup needs an 8 KiB alignment boundary. Allocating an entire
8 KiB block at that alignment left glibc no room for its own bookkeeping
between successive boundaries. Asking for the actual node area and page
metadata allowed adjacent worker pages to share a boundary.

The reference is `a10bc7ef5e`. The packed build changes only the worker page
allocation and metadata offset. Both used GCC 13.3 with `-g -O2`, glibc 2.39
and Linux x86-64 on an Intel Core i7-8700K. Two workers ran on CPUs 3–5.
Four rounds alternated build order. Each sample used a fresh R process.

| Workload | Reference RSS growth, KiB | Packed RSS growth, KiB | Reference CPU, ms | Packed CPU, ms |
|---|---:|---:|---:|---:|
| Pairlists | 122,276 | 63,244 | 335 | 266.5 |
| Lists of integers | 130,452 | 71,444 | 406.5 | 352.5 |
| Temporary nested lists | 334,528 | 174,748 | 746.5 | 666.5 |

Each row gives medians from [the raw observations](pages.csv). Each worker
built 524,288 entries. The first two workloads returned their lists. The last
one returned a single integer per worker. The script checks the caller's RNG
state and checks both answers after a full collection.

RSS growth is `returned_kib - before_kib`, measured immediately around the
map. For pairlists this amounts to 16.56 and 8.57 KiB per newly allocated
worker page, respectively. RSS includes other allocations by the process.
`peak_kib` is its high-water mark at return. `after_gc_kib` is measured after
checking the results, dropping them and collecting again. In the temporary
case the packed process still retained a median 160,336 KiB over its initial
RSS at this point. These measurements describe these three allocations on
this host. Timing varied with other activity on the machine.

## Releasing empty pages

A separate comparison starts with the packed build above. The release
build also frees completely empty worker pages beyond the idle budget at
the full free-list rebuild. Previously they moved to the session and
waited for a later page-release cycle. Live objects on mixed pages stay
in place in both builds.

| Workload | Packed RSS after GC, KiB | Release RSS after GC, KiB |
|---|---:|---:|
| 1,024 parked map inputs | 575,324 | 129,168 |
| 4,096 nested waits | 202,690 | 156,882 |

The numbers are medians of four [paired rounds](release.csv) on the same
host, pinned to CPUs 0–2 and 6–8. A fresh process ran each increasing
sequence of sizes. The table shows the last size in each sequence.

- [The map](parked.R) parks inputs behind a producer on a second worker.
  After resumption each input computes a scalar from a 30,000-element
  vector. The script checks against a fresh map and serial R, then calls
  `gc()` and records RSS.
- [The nested chain](nested.R) uses one worker. Each parent waits for its
  child. The caller releases the deepest invocation, checks the answer,
  calls `gc()`, polls for completion and records RSS.

Both scripts also collect and sample RSS while the calls are parked.
`gc_ms` covers the call to `gc()`. Within that interval, `stop_ms` measures
the wait for active readers to stop and `pause_ms` measures the ensuing
pause until dispatch resumes.
The after-GC measurement includes memory retained by the system allocator.
Freeing an R page can let the allocator return a much larger contiguous
region of previously freed memory to the operating system.

## List construction and bytecode stack checks

The reference is `b2fb698214`. The selected build adds direct initialization
of lists from evaluated arguments and reads the bytecode stack limit once
per interpreter loop. Both used the host and compiler above on CPUs 3–5.

| Workload | Width | Reference, ms/map | Selected, ms/map | Paired time ratio (quartiles) |
|---|---:|---:|---:|---:|
| Balanced arithmetic | 0 | 25.03 | 20.82 | 0.838 (0.818–0.884) |
| Balanced arithmetic | 2 | 16.91 | 13.83 | 0.807 (0.776–0.829) |
| Temporary nested lists | 0 | 35.39 | 32.95 | 0.875 (0.852–0.909) |
| Temporary nested lists | 2 | 25.31 | 22.33 | 0.852 (0.744–0.882) |
| Distinct results | 2 | 2.03 | 2.04 | 0.997 (0.899–1.008) |

Width zero runs `lapply()`. Width two runs `mtlapply()` with two workers.
Each [pair](loop-pairs.csv) uses the mean of the `drop` and `keep` times
per map, giving the two phases equal weight. The table reports medians
across rounds. The last column divides selected time by reference time
within each round and shows the median and middle half of those ratios.
The distinct-results timings show little change.

The [map benchmark](../../../map-benchmark.R) ran in fresh processes with
build order reversed each round. Other experimental builds were interleaved.
For each build, set `Rscript` to the path to `bin/Rscript`. Run the first
two workloads for eight rounds and the last for six.

```bash
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
bench=tests/native-thread/map-benchmark.R
taskset -c 3-5 "$Rscript" --vanilla "$bench" 0 full balanced temporary
taskset -c 3-5 "$Rscript" --vanilla "$bench" 2 full balanced temporary
taskset -c 3-5 "$Rscript" --vanilla "$bench" 2 full distinct
```

## Allocation headers

Starting with the selected build above, the next comparison adds the size
class directly to each new header and updates the allocation count and
free cursor once per new page. The table uses the same paired time ratios
and quartiles. Increments improved in both series. The second series found
little difference for temporary lists and no clear improvement for the
interpreted loop.

| Workload | Serial, 10 rounds | Two workers, 10 rounds | Two workers, 8 more rounds |
|---|---:|---:|---:|
| Increment | 0.964 (0.951–0.990) | 0.976 (0.934–0.999) | 0.957 (0.942–0.963) |
| Balanced arithmetic | 0.978 (0.962–1.009) | 0.992 (0.960–1.014) | 0.999 (0.926–1.013) |
| Distinct results | 0.960 (0.932–0.982) | 0.970 (0.904–1.018) | — |
| Temporary nested lists | 0.980 (0.951–1.032) | 0.970 (0.907–0.992) | 1.001 (0.989–1.015) |
| List allocation and reads | — | — | 0.966 (0.951–0.982) |
| Interpreted arithmetic | — | — | 1.022 (0.970–1.059) |

Use the same benchmark and CPU settings with `full increment balanced
distinct temporary` at widths zero and two. For the second series, insert
the following calls just before `data <- do.call(rbind, records)` in a
copy of the benchmark. Run it with `2 full increment balanced temporary
allocate interpreted`.

```r
measure("allocate", rep.int(8192L, 4L), compiler::cmpfun(function(n) {
    total <- 0
    for (j in seq_len(n)) {
        y <- list(j, j + 1L)
        total <- total + y[[1L]] + y[[2L]]
    }
    total
}), 24L)
measure("interpreted", rep.int(4096L, 4L), function(n) {
    total <- 0
    for (j in seq_len(n)) total <- total + (j %% 97L)
    total
}, 24L)
```

## Reproducing the page allocation and release measurements

Set `reference` and `packed` to the respective paths to `bin/Rscript`.
Run this Bash loop from the repository root, adjusting the CPU set to suit
the machine.

```bash
set -euo pipefail
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
dir=tests/native-thread/evidence/runtime-redesign/heap-pages
for trial in 1 2 3 4; do
    builds=(reference packed)
    if ((trial % 2 == 0)); then builds=(packed reference); fi
    for workload in pairs integers temporary; do
        for build in "${builds[@]}"; do
            taskset -c 3-5 "${!build}" --vanilla "$dir/measure.R" \
                "$build" "$trial" "$workload" 524288
        done
    done
done | awk 'NR == 1 || !/^build,/' > pages.csv
```

For the second comparison set `release` to the path of the updated
`bin/Rscript`. The two RSS columns in `release.csv` are
`parked_rss_kib` and `retained_kib` for the map, and `rss_kib` and
`idle_kib` for the nested chain.

```bash
for trial in 1 2 3 4; do
    builds=(packed release)
    if ((trial % 2 == 0)); then builds=(release packed); fi
    for build in "${builds[@]}"; do
        taskset -c 0-2,6-8 "${!build}" --vanilla "$dir/parked.R" \
            1 16 128 1024 > "$build-$trial-map.csv"
        taskset -c 0-2,6-8 "${!build}" --vanilla "$dir/nested.R" \
            0 1 10 100 500 1000 2000 4096 > "$build-$trial-nested.csv"
    done
done
```
