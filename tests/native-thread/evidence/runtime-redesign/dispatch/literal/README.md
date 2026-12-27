# Timing two literal map calls

With two or five workers, `mtlapply(1:2, identity)` in `edd2341600`
took 57–58% less time per call in continuous loops than the baseline
and 37–39% less than the previous revision. It still took 3.14–3.29
times as long as `lapply(1:2, identity)` in the same build and 3.89–4.17
times as long as stock R. Both worker widths took longer than width one
in every phase.

## Six rounds

Cells give pooled median microseconds per call on a Linux machine
with an Intel Core i7-8700K. Percentages and ratios above use the
unrounded medians for each build, width and phase. Width zero uses
`lapply()`. Width one runs `mtlapply()` in the session. Widths two and
five include pool creation on the first call.

| Build | Width | First | Idle | Warm | Burst | Drop | Keep |
|---|---:|---:|---:|---:|---:|---:|---:|
| Stock | 0 | 10.559 | 22.174 | 2.102 | 3.262 | 2.362 | 2.488 |
| Baseline | 0 | 11.660 | 26.842 | 2.979 | 3.953 | 3.214 | 3.260 |
| Previous | 0 | 11.492 | 26.772 | 2.868 | 3.858 | 2.990 | 3.122 |
| Candidate | 0 | 9.377 | 28.588 | 3.719 | 3.729 | 2.995 | 3.090 |
| Baseline | 1 | 72.768 | 45.212 | 6.256 | 4.903 | 3.930 | 4.141 |
| Previous | 1 | 75.878 | 49.565 | 6.790 | 5.400 | 3.875 | 3.935 |
| Candidate | 1 | 37.170 | 35.574 | 3.205 | 4.225 | 3.362 | 3.364 |
| Baseline | 2 | 440.736 | 144.699 | 22.130 | 23.871 | 22.717 | 22.806 |
| Previous | 2 | 441.211 | 155.854 | 16.980 | 19.178 | 15.564 | 15.718 |
| Candidate | 2 | 354.180 | 137.454 | 13.537 | 12.061 | 9.790 | 9.836 |
| Baseline | 5 | 598.128 | 155.541 | 24.042 | 23.553 | 23.051 | 23.213 |
| Previous | 5 | 561.187 | 156.508 | 19.127 | 19.954 | 15.702 | 15.994 |
| Candidate | 5 | 437.965 | 143.995 | 14.509 | 12.174 | 9.845 | 9.690 |

For `mtlapply()` the candidate had lower pooled medians than both earlier
revisions in every phase at each width. At widths two and five, all six
rounds agreed except after idle. At width two only three idle rounds
favored the candidate over the previous revision.

Stock `lapply()` had a lower median than the candidate’s `mtlapply()`
in every phase at every width. The candidate’s own `lapply()` also had
lower medians except for warm calls at width one. Even there, the
median of 21 warm calls favored `lapply()` in five of six rounds.

The candidate’s `lapply()` took longer than stock in every phase after
the first call, including 24–27% longer in continuous loops. Its pooled
idle and warm times exceeded both earlier revisions. Its drop time was
0.14% above the previous revision. Within individual rounds, the warm
median was lower than baseline in all six rounds and lower than the
previous revision in four.

## Measurement

The [map benchmark](../../../../map-benchmark.R) passes an evaluated input.
Here the [probe](literal.c) parses `lapply(1:2, identity)` or
`mtlapply(1:2, identity)` once and evaluates the whole expression each
time. It calls `Rf_eval` in the global environment of an embedded R
session with the JIT off. The interval includes evaluating `1:2` and
protecting the answer. It excludes startup, parsing and printing.

Each build and width gets a fresh process per round. The [driver](run.py)
reverses the order between rounds and limits OpenMP and OpenBLAS to
one thread each.

Each process times one first call, five calls after 100 ms idle, 21 warm
calls and seven bursts of 40 calls. Each idle, warm or burst sample
follows one untimed call. The idle pause follows that call. Each burst
retains all answers under one timer.

Two loops then run 50,000 calls each. Drop keeps the latest answer.
Keep stores every answer in a preallocated list. A full collection
precedes each loop. Automatic collection stays enabled during timing.
After timing, the probe checks all retained answers against `list(1L, 2L)`
and checks for pending tasks on threaded builds. The session seed must
match six draws per `mtlapply()` and none for `lapply()`.

`raw.csv` records each interval in nanoseconds using `CLOCK_MONOTONIC`.
The [summary](summary.csv) includes the unscaled median absolute
deviation. The median of 101 empty clock intervals per process, pooled
by build and width, was 13–14 ns. We left this cost in the timings.

## Reproduction

Run from this directory with four
[shared builds](../../../../../../doc/native-threads.md#build). Set
`stock`, `baseline`, `previous` and `candidate` to the build directories
for `e85781e32c`, `e898f6b99e`, `a10bc7ef5e` and `edd2341600`, respectively.
Set `cpus` to six physical cores, here `0-5`. Use a new output directory
for each run. Append `--smoke` for one shorter round.

```sh
gcc -std=c11 -O2 -Wall -Wextra -Werror -I"$stock/include" literal.c \
  -L"$stock/lib" -Wl,-rpath-link,"$stock/lib" -lR -o literal
taskset -c "$cpus" python3 -B run.py results \
  "$stock" "$baseline" "$previous" "$candidate"
```
