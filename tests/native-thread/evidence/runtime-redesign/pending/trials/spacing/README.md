# Spacing between two maps

The [plan](plan.md) describes the selector comparison. From this
directory on an otherwise quiet host, run the two overlays as follows.

```sh
build=../single-cpu/choice/selected
taskset -c 0-5 python3 -B run.py smoke "$build/control" "$build/selector" --smoke
python3 -B verify.py smoke --smoke --libraries "$build"
taskset -c 0-5 python3 -B run.py baseline "$build/control" "$build/selector"
python3 -B verify.py baseline --libraries "$build"
```

The first argument names a fresh child directory. The next two are
directories containing libR.so. Six rounds reverse the launch order on
even rounds, with a fresh R process for each width and library. Each
workload has 21 samples per gap, rotating which gap goes first.

To check an exported directory containing only `identity.csv`,
`raw.csv` and `summary.csv`, run `python3 -B verify.py baseline`.
The verifier uses Python 3.10 or newer. It checks that the two builds
have distinct SHA-256 digests and verifies the recorded build labels,
launch and gap order, sample counts and every paired summary. Use
`--libraries` to recompute the full file, executable section and
source hashes against a copy of the original build tree. This
requires objdump. For a later comparison, supply the build directory
names in order with `--names`.

The two calls evaluate the same public R expression. Only monotonic
clock reads separate them in `direct`. The `timers` case runs gc.time(),
proc.time() and Sys.time(). The `benchmark` case also runs thread_info()
first, like map-benchmark.R. This approximates the work between calls.
It omits benchmark bookkeeping and uses the same monotonic clock to
measure the second call in every case. Compare actual `gap_us` and
`map_us` for those three rows. In `sum1` through `sum4`, the session
instead sums preallocated double vectors of increasing length. These
leave the worker API untouched between the maps, as do `direct` and
`timers`.

Immediately after the second map, the session sleeps twice for 5 ms.
`extra_cpu_us` subtracts the second interval's process CPU from the
first within each sample. Process CPU can include late charges for
worker activity during the calls. Check `total_cpu_us` from just before
the first map through both sleeps as well. The raw data retain both
intervals' process, session and wall times. No timing cutoffs are used.

The summary compares each round's process medians. Ratios are trial
over control, deltas trial minus control. A change confined to the
benchmark gap would give little reason to alter the poll window.
If ordinary gaps also show a reproducible transition, compare a change
to the idle wait alone against the selected build. The same worker
budget is used while waiting for requests and table updates. Changing
the general polling helper would confound the experiment.
