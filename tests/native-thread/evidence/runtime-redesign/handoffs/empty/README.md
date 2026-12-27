# Skipping an empty publication queue

The control was `1370f9facd`. The trial (`guard`, `b6282b98c7`) adds four lines to
`reap_main()` in [threads.c](../../../../../../src/main/threads.c).
The session skips the process check and mutex round trip when there
are no publications, requests, collections or deferred finalizers to
handle. Pool startup and future access still check for a fork.

## Results

Median paired time on a completed future fell by 34–37% for the four
affected operations. Each row covers eight pairs of processes with two workers
and 100,000 calls per operation. The direct function returning `TRUE`
and cancellation of an already completed future are controls.

| Operation | Control, µs | Trial, µs | Paired ratio | Lower in |
|---|---:|---:|---:|---:|
| Direct | 0.244 | 0.249 | 0.989 | 6/8 |
| `cancel()` | 0.835 | 0.832 | 0.992 | 6/8 |
| `resolved()` | 1.316 | 0.834 | 0.633 | 8/8 |
| `thread_status()` | 1.377 | 0.900 | 0.652 | 8/8 |
| `wait()` | 1.334 | 0.854 | 0.641 | 8/8 |
| `wait_any()` | 1.429 | 0.945 | 0.661 | 7/8 |

For each workload below, cells show median paired wall-time ratios
(**trial / control**) and counts of lower times. `future` submits and
waits for one job. `batch` submits 128 and waits in input order.
Drop retains the last answer. Keep retains them all.

| Workload | Workers | First | After 100 ms idle | Warm | Burst of 40 | Drop | Keep |
|---|---:|---:|---:|---:|---:|---:|---:|
| `future` | 1 | 0.919 (6/8) | 1.205 (3/8) | 0.828 (4/8) | 0.894 (6/8) | 0.887 (8/8) | 0.889 (8/8) |
| `future` | 2 | 0.941 (5/8) | 1.121 (2/8) | 0.986 (4/8) | 0.874 (7/8) | 0.885 (8/8) | 0.893 (8/8) |
| `future` | 5 | 1.006 (4/8) | 0.980 (6/8) | 0.951 (5/8) | 0.917 (8/8) | 0.911 (8/8) | 0.898 (8/8) |
| `batch` | 1 | — | — | 0.908 (8/8) | — | 0.928 (8/8) | 0.947 (7/8) |
| `batch` | 2 | — | — | 0.914 (8/8) | — | 0.900 (8/8) | 0.923 (7/8) |
| `batch` | 5 | — | — | 0.923 (8/8) | — | 0.926 (6/8) | 0.915 (7/8) |

Both build orders favored bursts and continuous runs at all three widths.
The first call after idle took longer in both orders at widths one and two.
At width five the median idle ratio was 1.028 with control first and
0.968 with trial first. Single warm calls to `future` varied considerably.
With one worker the middle half of their ratios spanned 0.401–1.361.

The [rounds](rounds.csv) record medians within each process in µs per
call. Divide trial wall time by control wall time in each round before
taking the median. This can differ from the ratio of the two medians.
The [summary](summary.csv) includes unscaled median absolute deviations
and inclusive quartiles of those ratios. The two order columns give
medians over four rounds each. CPU time covers the process and has
millisecond resolution, so short samples can report zero.

## Reproduction

We used [shared builds](../../../../README.md#build-and-run) on Linux
x86-64, GCC 13.3 with `-g -O2` and an Intel Core i7-8700K. Only
`threads.o` differed between the two links. The shared library's
`.text` matched the original build byte for byte in the control.
During the 78.5-second series, unrelated work averaged 0.67 logical
CPUs including 0.29 on CPUs 0–5. Linux CPU pressure (`some`) was 0.3%.

Set `Rscript` to the common launcher and `build` to the chosen build
directory. Use the same packages and BLAS. Run from the source root.
In an odd round run [completed calls](completed.R) first, then
the [public benchmark](../../../../map-benchmark.R) at widths 1, 2 and
5. Start each pair with the control. Reverse the entire sequence on
even rounds. Set `reverse` to 1 for rounds 3, 4, 7 and 8, and 0 otherwise.
It reverses the order of the six completed operations within a process.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
export R_LD_LIBRARY_PATH="$build/lib"
suite=tests/native-thread
study=$suite/evidence/runtime-redesign/handoffs/empty
taskset -c 0-5 "$Rscript" --vanilla "$study/completed.R" 100000 "$reverse"
taskset -c 0-5 "$Rscript" --vanilla "$suite/map-benchmark.R" "$width" full future batch
```

We counted system calls separately. The [submission check](queued.R)
keeps the only worker busy until all 100 jobs are queued. Use the
session PID on the `START` marker and count its `getpid()` calls
through the corresponding `STOP`. For each of 100 submissions and
each of the four affected completed operations, the count fell from
two per call to one. The counts stayed at one for cancellation and
zero for the direct function.

```sh
out=$(mktemp -d)
strace -f -e trace=getpid,write -o "$out/completed" "$Rscript" --vanilla "$study/completed.R" 100 0
strace -f -e trace=getpid,write -o "$out/queued" "$Rscript" --vanilla "$study/queued.R"
```
