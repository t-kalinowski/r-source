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

## Reproduction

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
