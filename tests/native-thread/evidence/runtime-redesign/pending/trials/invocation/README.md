# Publishing a forced promise

We kept the existing promise writes. The trial slowed compiled
arithmetic in 70 of 72 paired comparisons across three widths.

With two background readers, the [trial](finish.patch) cut median
paired elapsed time by 16% for interpreted calls that forced their
argument and 24% for compiled calls. Calls that ignored the argument
took 6–7% longer. Each effect had the same direction in both process
orders. With no background jobs, neither direct call that forced its
argument showed a consistent improvement.

## Measurements

Each entry is the median of within-round elapsed time ratios.
The first two comparisons have four pairs each. The last two have
eight pairs each. In the last column, a win means the trial finished
sooner than control with two background readers.

| Case | Control / stock, quiet | Control, two readers / quiet | Trial / control, quiet | Trial / control, two readers | Wins |
|---|---:|---:|---:|---:|---:|
| Interpreted, forced | 1.097 | 2.443 | 1.017 | 0.837 | 8/8 |
| Interpreted, ignored | 1.045 | 1.665 | 1.034 | 1.063 | 2/8 |
| Compiled, forced | 1.126 | 1.896 | 1.009 | 0.761 | 7/8 |
| Compiled, ignored | 1.092 | 1.477 | 1.029 | 1.066 | 1/8 |
| `lapply(1:2, identity)` | 1.194 | 2.094 | 0.967 | 0.910 | 7/8 |

With two readers the two-input call took 5.61 µs in control and
5.16 µs in the trial. The corresponding medians without readers
were 2.68 and 2.59 µs. Stock R was measured in a separate series.
The [summary](summary.csv) gives medians in nanoseconds per call,
ratios, unscaled median absolute deviations of ratios, wins and
ratios grouped by which library ran first. It includes elapsed time
and CPU time charged to the session thread.

The [driver](public.R) passes a symbol to a one-argument closure
that returns its argument or a constant. It disables the JIT and
explicitly compiles the compiled cases. The final case calls ordinary
`lapply()`, which forces its first argument before calling the function.
Each case warms up for 2,000 calls and collects garbage before timing
200,000 direct calls or 20,000 two-input calls. Each active reader
repeatedly checks a shared flag. The driver verifies each reader's
progress during every case and checks the final result outside the timer.

The raw samples are in [base](base/pairs.csv), [active](active/pairs.csv),
[quiet-trial](quiet-trial/pairs.csv) and [active-trial](active-trial/pairs.csv),
in table order. Each pair uses two fresh processes. Process order reverses
on even rounds. Both processes reverse the case order in rounds two and
three of each group of four. The first and third series used logical CPU
3. The other two used CPUs 3–5, including the quiet runs in the second
series. `width` counts background jobs. `external_pinned_cpus` estimates
other CPU use on the selected CPUs during the process. GC time and
lookup counts cover the whole case. The library path in each row has
been replaced by a relative label after checking the library's text
hash. Both quiet and readers in the second series use control.

## Ordinary workloads

The full archive also includes 48 fresh processes with no added
background readers. Each process ran six workloads on CPUs 0–5.
Width zero runs `lapply()`. Widths two and five run `mtlapply()`,
except that `future` submits one job and waits for it.

Each cell gives two median trial/control elapsed time ratios over
eight rounds. The first loop kept only the last answer and the
second retained every answer. Values below one favor the trial.

| Workload | Width 0, drop / keep | Width 2, drop / keep | Width 5, drop / keep |
|---|---:|---:|---:|
| Two identities | 0.944 / 0.944 | 0.986 / 0.996 | 0.979 / 1.015 |
| 200 increments | 0.974 / 0.994 | 1.008 / 1.066 | 0.990 / 1.068 |
| Balanced arithmetic | 1.119 / 1.134 | 1.146 / 1.137 | 1.128 / 1.121 |
| Interpreted arithmetic | 0.985 / 1.028 | 0.998 / 0.982 | 0.999 / 0.938 |
| Future | 1.000 / 0.970 | 0.971 / 0.991 | 1.019 / 1.002 |
| Scalar writes | 1.018 / 0.992 | 1.025 / 0.997 | 0.981 / 0.981 |

The two-input serial call was faster in 15 of 16 loop pairs. With
two or five workers, retaining the increment results took about 7%
longer. The corresponding loops that dropped results changed by
about 1% in opposite directions.

Balanced arithmetic runs 40 compiled callbacks, each doing 32,768
additions. For single warm calls the ratios were 1.141, 1.132 and
1.185 at widths zero, two and five. Across warm calls and both loops,
all nine median ratios exceeded one in each process order. The trial
used more process CPU time in 71 of those 72 pairs. Each round uses
the same two processes for all phases at a given width.

The cost applies to these builds. The bytecode evaluator
(`bcEval_loop`) grew by 514 bytes and moved from offset `0x1724e0`
to `0x172310` in the measured libraries. This comparison cannot
separate the effects of code placement and generated instructions
from the cost of changing how a promise is published.

## Writer diagnostic

An unevaluated argument is marked before evaluation. On success, the
session stores the result, clears the mark and releases the promise's
environment. The trial announces these three writes together. It keeps
the value and environment reference adjustments, generation checks,
and the existing guard against readers of the same promise. Cleanup
and interrupted evaluations retain their own paths.

An untimed [GDB run](windows.gdb) used [six regions](windows.R)
in each build. With no jobs all three regions had zero writer
announcements. With one reader we observed the following counts.

| Case | Marks | Completion, control → trial | Cleanup | Total, control → trial |
|---|---:|---:|---:|---:|
| Interpreted | 1 | 3 → 1 | 2 | 6 → 4 |
| Compiled | 1 | 3 → 1 | 2 | 6 → 4 |
| Two-input call | 5 | 15 → 5 | 12 | 32 → 22 |

These count announcements. Closing the read gate requires a concurrent
reader of the same promise. All recorded completions used boxed values.
[Windows](windows.csv) gives the paired entry and exit counts.
[Announcements](announcements.csv) keeps the first two caller frames
for each entry. Each distinct address is numbered by first appearance
within its region. The two-input case includes one promise seen only
during cleanup.

## Verification and reproduction

Run `python3 -B verify.py` from this directory with Python 3.10 or later.
It verifies case and process order, reconstructs the timing summaries
and checks the writer sequences by promise. This needs only the
extracted files and the Python standard library.

To repeat the measurements, use comparable shared-library Linux builds.
[Identity](identity.csv) gives the source revisions, source hashes
and SHA-256 of each measured `libR.so` text section. Stock is
`e85781e32c`. Control is `068785bb5a`. For the trial apply
[finish.patch](finish.patch) to control and rebuild `eval.c`,
`envir.c` and `memory.c` with the updated internal declaration.
[combined.patch](combined.patch) is an alternative for `d86c3e596c`,
where a shared result must pass the heap limit check. The timings
above use only the first patch.

Set `stock`, `control` and `finish` to the three R build directories
containing `bin/Rscript` and `lib/libR.so`. The [replay](repeat.py) uses
the first of three selected CPUs for the single-CPU series and all three
for the other series. Give it a new output directory.

```sh
taskset -c 3-5 python3 -B repeat.py "$stock" "$control" "$finish" fresh
```

Run the separate [public check](publish.R) and writer diagnostic
with each threaded build. The check covers values across collection,
retained aliases and a worker retry after publishing its own frame.
The debugger commands use the x86-64 Linux argument register and
require symbols in `libR.so`.

```sh
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
for build in "$control" "$finish"
do
    export EXPECTED_LIBR="$build/lib/libR.so" R_LD_LIBRARY_PATH="$build/lib"
    "$build/bin/Rscript" --vanilla publish.R
    "$build/bin/R" --vanilla --slave -d gdb \
        --debugger-args="-nx -batch -x windows.gdb" -f windows.R
done
```

In the full archive, run `python3 -B ../operations/verify.py ordinary`
from the extracted invocation directory. This checks the uninstrumented
series against `ordinary/paired.csv` and `ordinary/summary.csv`. For
each workload and phase it pairs the median per-call times at the
same width within each round. The six cases for `ordinary/public.R`
are `identity increment balanced interpreted future write_scalar`
with the width and `full` as the first two arguments.
