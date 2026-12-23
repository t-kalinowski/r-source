# Temporary vectors and the cost of returning memory

The [first shared build](../2026-12-22-6a0df430f3/README.md#serial-r-and-short-calls)
made a 20,000-element vector calculation slower after earlier workloads.
We reproduced it on five workers with 60 calls of the same compiled R function.

```r
function(n) {
    x <- seq_len(n) / 1000
    sum(sin(x) * cos(x) + sqrt(x))
}
```

The first shared heap needed 8.17 ms on a fresh pool. After earlier
allocation-heavy jobs it needed 11.40 ms, with a median of 9,610
minor faults per batch. Reusing freed storage reduced that time to
**8.12 ms** and the median fault count to **zero**. On the earlier
allocator the same sequence took 8.14 ms.

## How allocation history affects the result

Each row shows medians from three fresh processes per build with five
timed samples each. The build order rotates. “First” runs the vector
map on a fresh pool. “After” first runs the arithmetic, closure and
allocation tests from the [short kernels](../2026-12-22-atomic-refcount/split.R)
in that process. Both have one warmup batch excluded from the medians. All results
matched serial R, with no promotions.

| History | Elements | Previous ms | First shared ms | Now ms | Previous faults | First shared faults | Now faults | Blocks reused now |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| First | 20,000 | 8.11 | 8.17 | 8.08 | 43 | 0 | 0 | 50 |
| After | 12,500 | 5.13 | 7.36 | 5.14 | 0 | 6,435 | 0 | 55 |
| After | 16,384 | 6.68 | 9.63 | 6.77 | 0 | 8,480 | 0 | 40 |
| After | 20,000 | 8.14 | 11.40 | 8.12 | 0 | 9,610 | 0 | 50 |
| After | 25,000 | 10.19 | 12.51 | 10.22 | 0 | 6,925 | 0 | 60 |
| After | 32,768 | 13.41 | 19.05 | 13.50 | 0 | 16,960 | 0 | 40 |
| After | 50,000 | 21.66 | 23.62 | 20.55 | 1,433 | 9,850 | 0 | 45 |
| After | 65,536 | 28.95 | 30.41 | 27.25 | 4,000 | 9,760 | 0 | 40 |
| After | 100,000 | 44.42 | 45.75 | 42.96 | 5,925 | 9,605 | 0 | 30 |
| After | 131,072 | 64.12 | 66.61 | 57.81 | 24,096 | 30,240 | 0 | 45 |

The [probe](vectors.R) counts process-wide minor page faults in Linux
`/proc/self/stat` before and after each map. A minor fault can occur
when the allocator has returned pages to the kernel and the next call
writes to the same addresses. These faults need no disk reads. Reuses
count allocations served from the worker's free vector blocks.

## Why keep vector blocks?

A separate system call trace of the first shared build showed repeated
`madvise(..., MADV_DONTNEED)` calls over spans of roughly 7.5 MiB.
The earlier allocator did not show that pattern. We varied glibc's
memory mapping and trimming thresholds in fresh processes running
the first shared build, with the same preceding workloads and 20,000
elements. The table shows the medians of 15 timed calls per setting.

| Threshold changed | Elapsed ms | Minor faults | System ms | RSS MiB |
| --- | ---: | ---: | ---: | ---: |
| default | 11.43 | 9,610 | 16.0 | 78.2 |
| mmap | 11.58 | 10,000 | 12.0 | 76.7 |
| trim | 12.61 | 7,380 | 12.0 | 88.2 |
| both | 8.14 | 0 | 0.0 | 115.7 |

Raising both thresholds to 16 MiB in the first shared build also
restored the earlier speed, without changing R code. Changing
either threshold alone left thousands of faults. This helped
distinguish allocator behavior from time spent tracing R objects.
The timing and resident memory effects depend on the system allocator.

At `af6c8ed70b`, each worker keeps at most 1 MiB of reusable vector
storage between calls and local collections. Blocks must be at least
8 KiB. Reuse requires the same byte size, independent of element type.
This keeps the list short and avoids changing process-wide allocation
policy. The budget is separate from the 1 MiB of empty small-object
pages per worker. Vectors reachable from a result or a shared binding
never enter the free list.

Keeping a few blocks in use can keep a larger part of a system
allocation arena resident. In the 20,000-element test after earlier
work, median process RSS went from 128.7 MiB on the previous allocator
to 78.3 MiB on the first shared heap and 115.9 MiB after reuse.
Process memory can grow by more than the size of the blocks saved.
The block budget applies to the individual allocations in an expression,
which can differ in size.

## Reproduction

Use the [five build paths](README.md#reproduce-the-measurements).
Run [vectors.sh](vectors.sh) for all sizes. The threshold controls used
the following command with neither variable, the first, the second or
both set. The starting configuration rotated across three rounds.

```sh
d=tests/native-thread/evidence/2026-12-23-af6c8ed70b
export TZ=UTC OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
MALLOC_MMAP_THRESHOLD_=16777216 MALLOC_TRIM_THRESHOLD_=16777216 \
  taskset -c 0-5 "$FIRST/bin/Rscript" --vanilla "$d/vectors.R" after 20000
```

The raw [vector measurements](vectors.csv) and [allocator controls](thresholds.csv)
include sample zero, the warmup excluded from these tables.
