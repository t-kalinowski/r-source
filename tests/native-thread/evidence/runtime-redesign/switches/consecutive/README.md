# Consecutive jobs on one worker stack

At `068785bb5a`, a worker can hand off a result, check for work and start
another job on the same stack. Each job gets a fresh interpreter. The
worker returns to its native stack to resume a suspended job, sleep or
shut down. The control was `1903b73df4`.

## Untraced timings

Continuous loops of `mtlapply(1:2, identity)` took 16% less time at width
two and 11% less at width five in the median pair when keeping the last
answer. Keeping every answer took 15% and 17% less time. All six pairs
at each width favored the new loop in both cases.

The table gives median µs per call in the loop keeping the last answer.
Ratios divide the new time by the control within each round. We report
their median and unscaled median absolute deviation. **Lower** counts
pairs with a shorter time after the change.

| Literal call | Workers | Control | New | Ratio ± MAD | Lower |
|---|---:|---:|---:|---:|---:|
| Two identities | 2 | 9.445 | 8.140 | 0.841 ± 0.014 | 6/6 |
| Two identities | 5 | 9.562 | 8.300 | 0.892 ± 0.059 | 6/6 |
| 200 increments | 2 | 88.462 | 88.937 | 1.014 ± 0.012 | 1/6 |
| 200 increments | 5 | 55.877 | 53.740 | 0.943 ± 0.039 | 4/6 |
| One future | 2 | 6.762 | 5.626 | 0.828 ± 0.039 | 6/6 |
| One future | 5 | 6.533 | 5.485 | 0.849 ± 0.046 | 6/6 |

[All phases](ordinary.csv) include a separate run of the [R
benchmark](../../../../map-benchmark.R). The ratios below cover the
first call and the call after 100 ms idle. The R benchmark omits the
first increment call. The first literal future at width two took longer
in every pair. The corresponding R benchmark split three pairs each way.

| Call | Workers | Literal first | Literal idle | R first | R idle |
|---|---:|---:|---:|---:|---:|
| Two identities | 2 | 0.998 | 0.942 | 1.118 | 0.971 |
| Two identities | 5 | 1.032 | 0.933 | 1.073 | 0.916 |
| 200 increments | 2 | 1.031 | 1.027 | — | 1.002 |
| 200 increments | 5 | 1.073 | 1.036 | — | 1.004 |
| One future | 2 | 1.102 | 1.050 | 0.999 | 0.951 |
| One future | 5 | 1.095 | 0.923 | 0.937 | 0.971 |

At width two, keeping all 2,000 lists of increments took 4.6% longer
with the literal probe and 3.1% longer in the R benchmark. A burst of 40
increment maps in R took 9.8% longer. At width five, retained increments
took 6.5% less time with the literal probe and 0.1% longer in R. A single
warm increment map took 12.4% longer with the probe and 9.8% longer in R.
The one-worker [queue of 1,000 parents](../../heap-pages/parents/reuse/)
had a ratio of 1.005 ± 0.031, with three pairs lower.

## Stack transfers

For 24,576 two-input maps per build, the [switch trace](transfers.csv)
recorded 42,197 runners in the control, each with a physical entry and
exit. The new loop admitted 40,232 runners with 2,259 pairs of transfers.
It avoided 37,973 pairs, **94.4%** of the pairs its own runners would
have needed with one pair per runner. Admissions can vary by schedule.

Each of 24,576 waits per build on one worker parked the parent, ran
the child on another stack and resumed the parent. Park and resume
together took 1,086.5 ns in the control and 1,081 ns after the change.
These sums exclude time spent waiting.

The [dispatch trace](dispatch.csv) follows the last runner to hand off
its result. At width two, keeping the last two-input answer, the median
from releasing the pool lock to entering the evaluator fell from 0.669
to 0.114 µs. From heap retirement to handoff it fell from 0.679 to
0.095 µs. Tracing can affect scheduling. The tables use separate runs
without tracing.

## Reproduction

Use Linux [shared builds](../../../../README.md#build-and-run) of
`1903b73df4` and `068785bb5a`. We used GCC 13.3, `-g -O2`, reference BLAS
and six physical cores on a Core i7-8700K. Use absolute paths. Set
`source` and `target` to those checkouts and `old` and `new` to their
respective build directories.

From the latest source root, copy the measurement files into the
`068785bb5a` checkout. Leave `src` unchanged. The trace script derives
the source path from its location and checks it against the build.
Apply the [extension](literal.patch) to the [literal probe](../../dispatch/literal/)
and compile once.

```sh
path=tests/native-thread/evidence/runtime-redesign
d=$target/$path
cp -R "$path/dispatch" "$path/switches" "$d/"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
patch -s -F0 -o extended.c "$d/dispatch/literal/literal.c" < "$d/switches/consecutive/literal.patch"
gcc -std=c11 -O2 -Wall -Wextra -Werror -I"$old/include" extended.c \
  -L"$old/lib" -Wl,-rpath-link,"$old/lib" -lR -o literal
```

Set `case` to `identity`, `increment` and `future` in turn. For each
case set `width` to 2 then 5. At each width run `name=control` with
`lib=$old/lib`, then `name=chained` with `lib=$new/lib`.

```sh
R_HOME="$old" LD_LIBRARY_PATH="$lib:$old/lib:/usr/local/lib" EXPECTED_LIBR="$lib/libR.so" \
  taskset -c 0-5 ./literal "$width" "$name" full "$case"
```

Repeat with `map-benchmark.R` in `full` mode, then drain the queue at
width one. Reverse the entire launch order on even rounds. Each of six
rounds uses fresh processes. Take the median per phase before pairing.
The queue reports µs per parent. CPU ratios use process CPU time. The
`control_first` and `chained_first` columns give median ratios by
launch order.

Separately, run the copied diagnostics for both builds.
Use a fresh `out` directory each round and reverse build order on even
rounds. The control's original switch script lacks the job counters.
Temporary source paths in `__FILE__` strings can change the layout of
the linked library.

```sh
taskset -c 0-5 python3 -B "$d/dispatch/trace.py" "$old" "$out/dispatch-old" --control-source "$source"
taskset -c 0-5 python3 -B "$d/switches/measure.py" "$old" "$out/switch-old" --source "$source" > "$out/old.csv"
taskset -c 0-5 python3 -B "$d/dispatch/trace.py" "$new" "$out/dispatch-new"
taskset -c 0-5 python3 -B "$d/switches/measure.py" "$new" "$out/switch-new" > "$out/new.csv"
```

Pool counts and take the median across process medians for durations.
Runner counts per map and overlap fractions use the median of process
means. To reproduce the [earlier study](../../dispatch/results.md#reproduction)
use the scripts and link rules from `edd2341600`.
