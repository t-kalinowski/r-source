# Compact integer loops and promised arguments

We measured two evaluator changes separately against `9c573a777b`.

- `std` reads the two endpoints created by `SETSTACK_INTSEQ` with `INTEGER0`
  in `STEPFOR`. The stack tag identifies the ordinary two-element vector.
- `head` protects the first cell of the promised argument list directly.
  This saves one cons cell per call to `promiseArgs`, including calls where
  the first argument comes from `...`.

## Repeat measurements

The [map benchmark](../../../map-benchmark.R) uses `lapply()` at width zero
and `mtlapply()` at width two. The repeat ran eight rounds on CPU 3 for
`std` and six rounds on CPUs 3–5 for `head`.

| Build | Workload | Width | Control ms/map | Changed ms/map | Paired elapsed ratio (quartiles) | CPU ratio |
|---|---|---:|---:|---:|---:|---:|
| std | balanced | 0 | 21.359 | 18.012 | 0.861 (0.843–0.883) | 0.860 |
| std | temporary | 0 | 24.925 | 24.853 | 0.997 (0.985–1.009) | 0.997 |
| head | increment | 0 | 0.138 | 0.129 | 0.944 (0.909–0.990) | 0.943 |
| head | increment | 2 | 0.113 | 0.112 | 0.970 (0.939–0.999) | 0.972 |
| head | distinct | 0 | 1.572 | 1.595 | 1.005 (0.995–1.015) | 1.002 |
| head | distinct | 2 | 1.265 | 1.229 | 0.972 (0.911–1.040) | 0.970 |
| head | named | 0 | 0.174 | 0.166 | 0.936 (0.871–0.967) | 0.857 |
| head | named | 2 | 0.173 | 0.159 | 0.961 (0.885–1.045) | 1.000 |

Balanced arithmetic took less time in all eight pairs. On `increment`,
`head` reduced automatic collections from 10 to 9 when dropping answers
and from 11 to 10 when keeping them in every repeat pair. Elapsed time
fell in four of six rounds at each width. The distinct-result timings
were mixed. The short `named` runs used only a few milliseconds of CPU
per phase, close to the timer's millisecond resolution.

[All rounds](rounds.csv) are in process order. For each build and round,
divide each phase's elapsed or CPU total by its call count, then average
`drop` and `keep` with equal weight. Divide changed by control within
that round. The table gives medians of the times and ratios, with
inclusive quartiles. The CSV also gives the median warm call in
microseconds and each phase's automatic collection count.

## Initial trials

On CPUs 0–5 we first ran six rounds at widths 0, 2 and 5 with other builds
active on this host. The two repeats above used a quieter host.

- `runs` compared control, `std` and `step` on `balanced uneven temporary`.
  The CPU ratios for `std` on arithmetic ranged from 0.882 to 0.944.
  Serial temporary lists took 11.5% longer in this trial. That slowdown
  did not recur in `serial-check`. Storing the first integer and direction
  in the loop state (`step`) enlarged every loop's allocation and gave
  less consistent arithmetic results.
- `heads` compared control, `head`, `subset` and `both` on
  `increment distinct named`. The `subset` experiment skipped unnecessary
  argument and attribute checks in default `[[`. The `both` build
  combined `head` with `subset`. On two-worker `distinct`, the CPU ratio
  for `head` alone was 1.030 and for `both` versus `subset` it was 1.182.
  We repeated the argument-list change alone in `head-check`.

## Reproduction

Use the [shared build](../../../README.md#build-and-run) on Linux.
The trials used GCC 13.3, `-g -O2`, glibc 2.39, reference BLAS and an
Intel Core i7-8700K. Start each build at the control revision. Apply
`a6ca44397b` alone for `std` and `ee8a0590e6` alone for `head`. The
recorded trials relinked the changed objects into a private copy of the
shared library for each build. Set `Rscript` to that build's `bin/Rscript`.

Run each command in a fresh process for the indicated build and width.
Follow the build and width order in `rounds.csv`. For the second round
of each pair reverse the first round's order.

```bash
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
bench=tests/native-thread/map-benchmark.R
# serial-check, control and std
taskset -c 3 "$Rscript" --vanilla "$bench" 0 full balanced temporary
# head-check, control and head
taskset -c 3-5 "$Rscript" --vanilla "$bench" 0 full increment distinct named
taskset -c 3-5 "$Rscript" --vanilla "$bench" 2 full increment distinct named
```

For separate correctness checks, run the same `Rscript --vanilla` with
[`live-bytecode.R`](../../../live-bytecode.R) for compiled loops,
[`dots.R`](../../../dots.R) for forwarding and
[`shared-promises.R`](../../../shared-promises.R) for forcing and unwinding.

## Instruction counts

[Callgrind totals](instructions.csv) count instructions in six warmed
serial regions, with no worker jobs. Divide by `units` for instructions
per input or loop iteration. The loop change saved exactly 20 instructions
per iteration in arithmetic and temporary list construction. The argument
change saved 100–122 instructions per input in the four callback workloads.

With Valgrind and its development headers installed, set `R` to the build's
`bin/R` and `label` to `control`, `std` or `head`. Run from the source root.
The [driver](driver.R) checks each result against a warm call. The
[measurement hooks](measure.c) delimit the calls. Valgrind 3.22 reported
a `brk` growth warning on all three runs. All six regions completed and
the results matched across builds.

```bash
probe="$PWD/tests/native-thread/evidence/runtime-redesign/evaluator"
work=$(mktemp -d)
cp "$probe/measure.c" "$probe/driver.R" "$work/"
cd "$work"
"$R" CMD SHLIB measure.c
"$R" -d valgrind --vanilla --slave -f driver.R \
    --debugger-args="--tool=callgrind --instr-atstart=no --callgrind-out-file=$label"
grep -E 'Trigger:|^summary:' "$label".[1-6]
```

## Promise cleanup

We left `clearPromise` unchanged. On `58ae7e40cb` the two guards below
saved 36.8 of 5,619.2 instructions per input in the serial `increments`
profile. With workers active, the session can also avoid scanning for
readers of that promise. The timing results were inconclusive.

| Readers | Argument | Elapsed | Session CPU (quartiles) | Process CPU |
|---:|---|---:|---:|---:|
| 0 | forced | 1.055 | 1.055 (0.946–1.286) | 1.052 |
| 0 | unforced | 1.032 | 1.032 (0.964–1.104) | 1.032 |
| 2 | forced | 0.912 | 1.027 (0.962–1.087) | 1.064 |
| 2 | unforced | 0.957 | 0.977 (0.948–1.034) | 1.048 |

These are median paired ratios of `skip` to control across eight rounds.
Session CPU comes from `/proc/thread-self/schedstat`. Process CPU includes
the readers. With two readers, `skip` took less elapsed time in 10 of 16
pairs, less session CPU in eight and less process CPU in five. Other
work used 26% of the three selected CPUs' capacity during the study.

To reproduce `skip`, replace the calls to `SET_PRVALUE` and `SET_PRENV`
in `clearPromise` in `src/main/eval.c` at `58ae7e40cb` with these lines.

```c
if (PROMISE_IS_EVALUATED(p)) SET_PRVALUE(p, R_UnboundValue);
if (PRENV(p) != R_NilValue) SET_PRENV(p, R_NilValue);
```

Run a fresh process per row in [sample order](readers.csv) with the
given `width` and `kind`. Set `build` to the control or skip build directory.
The [script](readers.R) times one `lapply()` over 200,000 inputs after warmup.
The callback increments its argument or ignores it to create an empty
integer vector. Each active worker must advance its lookup count while
reading the shared release flag. The script checks results outside the timer.

```bash
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
probe=tests/native-thread/evidence/runtime-redesign/evaluator/readers.R
taskset -c 3-5 "$build/bin/Rscript" --vanilla "$probe" "$build/lib" "$width" "$kind"
```
