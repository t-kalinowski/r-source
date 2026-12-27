# Separating the runtime changes

Six rounds compared nine builds at width two. Each process ran the same
[map benchmark](../../../map-benchmark.R) on CPUs 3–5 of an Intel Core
i7-8700K with GCC 13.3, `-g -O2`, and one OpenBLAS and OpenMP thread.
The build order reversed each round. There was other activity on this
host. The [full table](maps.csv) includes variation, CPU time, idle CPU,
collection counts, stop and pause times, peak and retained memory, and
the cost of reclaiming discarded results.

## Dispatch

For two calls to `identity`, polling cut the time per map in a burst.
It used more CPU over a continuous run. Neither change reduced the cost
of starting a new pool. A first call after 100 ms idle took much longer
than a call within a burst.

| Stage | First, µs | After idle, µs | Burst, µs/map | Drop, µs/map | Drop CPU, ms |
|---|---:|---:|---:|---:|---:|
| Baseline | 451 | 126 | 33.3 | 32.8 | 1,862 |
| Adaptive polling | 593 | 124 | 16.5 | 19.3 | 2,804 |
| One shared descriptor | 507 | 139 | 15.1 | 16.7 | 2,122 |

A burst uses 40 maps. Drop uses 50,000 maps with automatic collection.
Median CPU time during the 100 ms idle interval was zero at the timer's
millisecond resolution for these builds. [Instrumented timings](../dispatch/)
measure the actual handoff, trace and assembly on separate runs.

## Allocation retirement and result placement

The table shows the ratio of median wall times before and after each
change. A value above one is faster. Each cell gives **one warm call /
continuous drop / continuous keep**. The first change included allocation
and ownership changes. Direct stores removed the final placement loop.
The largest improvement was for the 8 MiB vector. The distinct-object
gain on drop did not carry over to keep, and several other cases slowed
down. Removing a pass alone did not guarantee a faster map.

| Workload | Retirement vs GC | Direct stores vs retirement | Both vs GC |
|---|---|---|---|
| Two identities | 1.00 / 0.72 / 0.78 | 1.15 / 1.11 / 1.04 | 1.16 / 0.80 / 0.82 |
| 200 increments | 0.98 / 0.78 / 0.63 | 1.17 / 0.83 / 1.08 | 1.14 / 0.65 / 0.69 |
| Balanced arithmetic | 0.90 / 0.77 / 0.81 | 0.91 / 0.98 / 0.97 | 0.82 / 0.76 / 0.78 |
| Distinct results | 1.07 / 1.16 / 0.96 | 1.03 / 1.01 / 0.98 | 1.10 / 1.17 / 0.94 |
| One vector | 3.20 / 2.28 / 1.47 | 1.13 / 1.03 / 1.05 | 3.60 / 2.36 / 1.54 |
| Temporary lists | 0.99 / 0.86 / 0.85 | 0.79 / 0.96 / 0.88 | 0.78 / 0.83 / 0.75 |

## Reproducing the map series

| CSV label | Source | Change since the preceding row |
|---|---|---|
| `baseline` | `e898f6b99e` | Original threaded runtime |
| `spin` | `552747ad20` | Adaptive polling |
| `dispatch` | `c085587eae` | Claim inputs before admitting runners |
| `gc3` | `bc47d33604` | Coordinate collections and root scans |
| `stage4` | `70602dba23` | Retire private access by page |
| `stage5` | Isolated direct-store build below | Write once per output slot |
| `stage6` | `149ffa66bf` | Per-evaluation stacks, pinned resumption and related lookup changes |
| `stage7` | `c459cdf55a` | Lazy supplied arguments |
| `previous` | `a10bc7ef5e` | Subsequent RNG, binding and heap changes |

The direct-store snapshot isolates the two direct-store commits before
adding stack switching. To reproduce it, extract `70602dba23` into an
empty directory `$stage5`, then apply the combined source changes by
three-way merge. The files from this merge were compared byte for byte
with the measured source.

```sh
git archive 70602dba23 | tar -x -C "$stage5"
tmp=$(mktemp -d)
for file in $(git diff --name-only 99585c70d3^ 8c1c53afb7 -- src)
do
    git show "99585c70d3^:$file" > "$tmp/before"
    git show "8c1c53afb7:$file" > "$tmp/after"
    git merge-file "$stage5/$file" "$tmp/before" "$tmp/after"
done
```

Use the [same configuration](../../../README.md) for each shared build.
From this checkout, set `Rscript` to the appropriate executable and run
one fresh process for each build in each round.

```sh
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
taskset -c 3-5 "$Rscript" --vanilla tests/native-thread/map-benchmark.R \
  2 full identity increment balanced distinct vector temporary
```

For wall time take the median in each process, then the median and median
absolute deviation of the six process values. The CSV's two speedup
columns take medians of **within-round** time ratios. CPU and memory
columns are medians over all matching samples. Empty fields indicate
unavailable counters or inapplicable phases.

## Why automatic private collection remains

In an earlier [five-round experiment](collections.csv), each map had
two inputs and two workers. Each input built and discarded short lists
over 65,536 iterations and returned a scalar sum. The times cover five
maps. Explicit `gc()` already traced all evaluations.
Changing the automatic trigger to request a joint collection increased
elapsed time at each of the three starting budgets tested.

| Collection policy | Wall, ms | CPU, ms | Joint collections | Paused, ms | Fresh pages | Reclaim, ms |
|---|---:|---:|---:|---:|---:|---:|
| Original threaded runtime | 88.2 | 172 | 0 | 0 | 122 | 23.1 |
| Shared GC with private temporaries | 95.0 | 182 | 0 | 0 | 122 | 17.8 |
| Joint at 8,192 nodes | 322.6 | 412 | 361 | 203.1 | 122 | 16.0 |
| Joint at 65,536 nodes | 130.0 | 222 | 35 | 25.7 | 3,702 | 15.4 |
| Joint at 262,144 nodes | 152.6 | 297 | 5 | 5.6 | 17,608 | 19.8 |

The private variant collected locally 400 times in the median sample.
Joint collection at the largest budget used many more pages even though
it paused less often. The nested chain also favored private collection
at 73.6 ms versus 96.2–116.7 ms for the three joint variants. The same
experiment includes distinct results and atomic vectors as controls.
These are historical comparisons of collector policies. The snapshot
predates the subsequent page packing and release changes.

The [workloads](collections.R) ran in fresh processes with arguments
`2 1` and alternating build order. The experimental builds changed the
worker's initial `h->nsize` in `memory.c` and requested `LIVE_GC` from
`R_gc_internal()` when outside a host call with no active lookup. That
request ran `R_gc_lite()` on the session. An allocation during a host call
or pending request still used the local collector. The final result of
each batch was checked outside the timed loop. Reclamation is a separate
full collection after dropping the last result.
