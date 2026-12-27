# Timing individual maps and sustained workloads

Build stock R, the previous threaded revision and the candidate with the
same compiler and flags. On an otherwise idle Linux host, choose CPUs on
separate physical cores. Allow a core for the coordinator.

```sh
taskset -c 0-5 python3 tests/native-thread/run-shared.py \
  /path/to/stock/bin/Rscript /path/to/candidate/bin/Rscript /tmp/map-run \
  --maps --baseline /path/to/baseline/bin/Rscript --widths 1 2 5
```

The runner starts a fresh R process per build and width, limits OpenBLAS
and OpenMP to one thread, and reverses the process order on the second
round. Use `--rounds` to change the number of rounds. Width zero measures
`lapply()` in each build. Width one measures the serial `mtlapply()` path.
Widths two and above exercise the worker pool. Omit `--baseline` to
compare just the candidate and stock R.

For a short check, add `--quick --cases identity increment`. Quick mode
reduces the number of idle and compute samples and shortens the sustained
batches, which may then finish before automatic collection.

| Workload | Input and work per map |
| --- | --- |
| `identity` | Two integers passed to `identity` |
| `increment` | 200 integers incremented by one |
| `balanced` | 40 inputs with 32,768 additions each |
| `uneven` | Eight longer loops followed by 32 shorter ones, the same total work as `balanced` |
| `native` | 40 inputs, each summing 262,144 sine values in native vector loops |
| `distinct` | 2,000 nested lists from a named integer vector |
| `named` | 200 nested lists from a named compact range, exercising ALTREP |
| `vector` | One 8 MiB numeric vector |
| `temporary` | 20 inputs, each building a chain of 8,192 lists and returning a scalar |

Use `--cases interpreted` to measure an uncompiled R loop. Each map has
four inputs. For each input, the callback sums `j %% 97L` for `j` from
1 to 4,096. The full profile runs 24 maps in each continuous phase.

To compare futures and shared writes in a separate run, add
`--cases future batch write_scalar write_list` to the command above and
choose a new output directory. The default set of map workloads stays
the same.

| Workload | One timed call |
| --- | --- |
| `future` | Submit `identity(1L)` and immediately wait for the answer |
| `batch` | Submit 128 futures, then wait for all 128 in input order |
| `write_scalar` | Map over eight environments, assigning 512 successive integers to one binding in each |
| `write_list` | Repeat the same 4,096 writes with two-element lists |

Widths one and above use real futures for `future` and `batch`. Width
zero runs the same callbacks directly with `lapply()`. Compare
`speedup_baseline` to measure changes in the cost of futures.
For both write workloads, each input uses its own environment, shared
with the caller. The script resets the bindings before each timed sample
and checks their final values afterward. Divide wall time per call by
4,096 for the average cost per write including dispatch.

## Interpreting the output

Each raw CSV records wall time for the whole sample, microseconds per
map and process CPU time. `summary.csv` gives medians, unscaled median
absolute deviations and speedups. A speedup above one means less elapsed
time than the reference. `speedup_lapply` uses the same build's serial
time. `speedup_baseline` compares the same width and phase between
revisions. When width one is included, `speedup_width_one` compares
each threaded width to that build's serial `mtlapply()`. The summary
also reports input throughput and medians of the memory, collection
and runtime counters for each phase. The measured wall time includes
timer overhead. `timer_us`
reports the median of 101 empty intervals. Use the batch timings to
check results near the clock's resolution. CPU time can round to zero for
short calls.

- `first` includes pool startup on the two-input map or single future
  when it starts the run. `idle` measures
  the first call after 100 ms of inactivity and records CPU use during
  that interval.
- `warm` times one call after a warmup. `burst` times 40 consecutive
  calls after a warmup.
- `drop` retains the last result. `keep` saves all results. These loops
  run without explicit collection. The full profile runs 50,000
  two-input maps and 2,000 maps of 200 increments in each phase.
  For `distinct`, compare 100 calls in `drop` and 25 in `keep` across
  builds. Retaining all 100 calls on `e898f6b99e` exhausted its cons
  cells.

The script checks the retained results, names, order and caller RNG state
outside each timed loop. An automatic nonempty map or individual future
consumes six caller draws. `auto_gc` counts automatic session collections between the two
explicit collections bracketing the batch, including any during checks.
`gc_ms` measures the session's reported GC time during the timed loop,
with collection timing enabled for every build.
`reclaim_ms` times the subsequent full collection after dropping results.
`rss_kib` and `retained_kib` measure resident memory before and after
that collection. `peak_kib` is the largest `VmHWM` read from
`/proc/self/status` across all cases so far. The reading can fall
after releasing a large vector. Use `--cases` with one workload to
isolate its peak.

Runtime counters absent from a build appear as `NA`. Where available,
`gc_wait_ms` measures the time waiting for readers to stop and
`gc_pause_ms` measures the subsequent pause. To exercise collection
while a worker runs native code, run the shared heap benchmark without
`--maps`. Its `native_gc` case lets the caller compute while a worker
executes `stats::cov()`, then times a full collection. Check
`pending_before_gc` to see whether the job had already finished.
