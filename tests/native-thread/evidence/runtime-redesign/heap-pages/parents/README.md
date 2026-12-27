# One worker and 1,000 queued parents

A gate held the only worker until the session queued 1,000 parents
and verified their states after a full collection.

## Results

The [queue measurements](queue.csv) give six rounds per build.
Times are medians ± unscaled median absolute deviations. RSS columns
give medians in MiB. The peak covers startup through the drain and
can be lower than RSS after the final collection.

| Directory | Revision | Drain, ms | CPU, ms | Peak RSS | RSS after GC |
|---|---|---:|---:|---:|---:|
| `baseline` | `e898f6b99e` | 53.21 ± 1.80 | 62 ± 3 | 63.18 | 63.40 |
| `candidate` | `a10bc7ef5e` | 82.41 ± 0.59 | 95 ± 1 | 96.05 | 79.81 |
| `verified` | `1370f9facd` | 37.91 ± 0.80 | 76 ± 0.5 | 63.88 | 64.10 |
| `selected` | `edd2341600` | 46.38 ± 1.11 | 92 ± 2 | 63.80 | 64.02 |

Divide each `selected` measurement by the reference in the same round
and take the median of the six ratios. The drain took 43% less time
than `candidate` with 34% lower peak RSS. CPU time fell in four of six
rounds. Against `baseline` the drain took 13% less time but used 45%
more CPU time.

Against `verified`, the drain took 24% longer and used 24% more CPU
time. Both rose in every pair, in both build orders. Peak RSS changed
by less than 1% in every pair. The two newer builds each used about
two CPU seconds per second of elapsed time during the drain. These
measurements cover several runtime changes and cannot isolate the cause.

## What the two runs measure

In `queue`, each parent called `wait(background(identity, i))`.
`drain_ms` and `cpu_ms` cover opening the gate through retrieving all
answers in order. CPU time includes both threads. `queue.csv` reports
resident memory from Linux `/proc/self/status` in KiB before opening the
gate, with answers held and after dropping all handles and answers,
collecting and polling. `reclaim_ms` times that final collection and
poll. `peak_kib` includes startup through the end of the drain.

The [overlap measurements](overlap.csv) came from separate processes
that recorded three `Sys.time()` readings per parent and child pair.
The parent opened an interval before submission and closed it after
`wait()` returned. The child read the clock just before returning.

- `peak_open` is the maximum number of open parent intervals. It includes
  execution in the parent and can exceed the count of suspended stacks.
- `starts_before_child` counts starts when at least one earlier parent's
  child had yet to reach its marker.
- `starts_during_handoff` counts starts after an earlier child's marker
  while that parent's interval was still open. The gap includes the
  rest of the callback, publication, scheduling and instrumentation.

A start can contribute to both counts for different earlier parents.
The peak was one interval for `baseline`, 500–501 for `candidate`
and two for both newer builds. In each `candidate` run, 998 parents
started before an earlier child reached its marker. All other builds
had zero such starts. In the newer builds all overlap occurred during
handoff, with 691–786 starts for `verified` and 465–651 for `selected`.
These ranges describe the instrumented runs only.

[Both runs](parents.R) check every answer and the caller's RNG state
after six draws per submission, including the gate. Children reserve
from their parent's stream. The runs require zero host calls, promotions
or jobs with exclusive access, and no pending jobs or live tasks after
cleanup. A [separate check](audit.R) retained the child handles to
verify these access counts and worker one with `thread_info(job)` on
all 2,000 jobs in both recent builds.

## Reproduction

Use the [shared build settings](../../../../README.md#build-and-run)
and the directory names in the table. The runner labels each row with the
directory's final component.

Run from here with Python 3.10 or newer. Set each variable to the
corresponding build path and choose a new output directory, `$out`.
The [runner](run.py) starts a fresh R process for each mode and build.
Odd rounds run `queue` in table order and then `overlap` in table order.
Even rounds reverse the entire sequence. Six rounds use 48 processes.

```sh
unset R_LD_LIBRARY_PATH
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
taskset -c 0-5 python3 run.py "$out" "$baseline" "$candidate" "$verified" "$selected"
for build in "$verified" "$selected"
do
    taskset -c 0-5 "$build/bin/Rscript" --vanilla audit.R
done
```
