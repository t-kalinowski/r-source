# Writing shared environment bindings

Two workers assigning different bindings of one S4 environment could
both write back its S4 flag. The [public regression](../../../live-references.R)
starts the two writers together. ThreadSanitizer reported a race in
`subassign3()` before `58ae7e40cb`. After the fix the test passed in
regular, AddressSanitizer and ThreadSanitizer builds. It also checks that
R restores the flag if an active setter on the caller clears it.

Each map performs 512 assignments on each of eight environments.
Skipping the S4 check on borrowed environments removes one lookup per
assignment. With two workers the request count fell from 8,234 to
4,138 per scalar map and from 20,522 to 16,426 per list map. This count
includes reads completed on the worker. Every variant still sent 4,096
requests per map to the session.

## Request dispatch

A worker could wait for the binding tables to reopen just to send a
request to the session. We compared skipping reader admission for three
kinds of writes with skipping it for every session-only operation.
Parking for the reply still releases any read slot held by the worker.

Start the dispatch builds from `39fa304d6d` and apply only these changes.

- `control` uses that revision unchanged. `s4` adds `58ae7e40cb`.
- `direct` changes only `dispatch_request()` in
  [threads.c](../../../../../src/main/threads.c). For `LIVE_DEFINE`,
  `LIVE_SET` and `LIVE_REMOVE`, call `session_request(job)` directly.
  Keep the lookup logic for all other modes, then count and checkpoint
  every request. `both` combines this change with `s4`.
- `general` adds only `2f5fee1030` to `s4`. It groups worker reads in
  [RLiveLookup](../../../../../src/include/Rlivecontext.h) and sends all
  remaining requests directly to the session. Rebuild all objects that
  include this header.

## Wall time

Cells give median paired time ratios for **warm / drop / keep**.
The numbers in the column headings count workers. Below one means less
time. Warm measures one map after warmup. Drop and keep measure 12 maps,
retaining only the last result or all results, respectively.

| Rounds | Comparison | Scalar, 2 | List, 2 | Scalar, 5 | List, 5 |
|---:|---|---:|---:|---:|---:|
| 6 | `s4` / `control` | 0.969 / 0.969 / 0.950 | 0.910 / 0.956 / 0.940 | 0.995 / 0.997 / 1.025 | 0.983 / 1.002 / 1.008 |
| 6 | `direct` / `control` | 0.979 / 0.990 / 0.997 | 0.976 / 1.000 / 0.989 | 0.862 / 0.860 / 0.861 | 0.857 / 0.865 / 0.872 |
| 6 | `both` / `s4` | 1.000 / 0.980 / 0.998 | 1.064 / 1.068 / 1.006 | 0.776 / 0.788 / 0.784 | 0.881 / 0.871 / 0.847 |
| 12 | `both` / `s4` | 0.889 / 0.875 / 0.920 | 0.958 / 0.986 / 0.979 | 0.730 / 0.741 / 0.679 | 0.875 / 0.904 / 0.840 |
| 12 | `general` / `s4` | 0.916 / 0.925 / 0.953 | 0.945 / 0.970 / 0.968 | 0.711 / 0.743 / 0.705 | 0.877 / 0.883 / 0.811 |
| 12 | `general` / `both` | 1.058 / 1.031 / 1.011 | 1.013 / 0.978 / 1.037 | 1.006 / 1.028 / 1.028 | 0.981 / 1.015 / 0.970 |

With five workers, `general` reduced median paired wall time relative
to `s4` by 26–30% for scalar writes and 12–19% for list writes.
Median paired CPU ratios were 0.706–0.743 and 0.866–0.884, respectively.
For each phase, `general` was faster in at least 11 of 12 scalar pairs
and at least 9 of 12 list pairs.

The middle half of every wall time comparison between `general` and
`both` included one. Grouping worker reads avoids maintaining a separate
list of writes. These measurements cover writes only.

The two-worker list results varied. In the first series `both` took
about 7% longer than `s4` in drop. In the repeat, the middle half of
`general` / `s4` ranged from 0.932 to 1.074 in drop and from 0.905 to
1.012 in keep.

Other work averaged 0.62 of the host's 12 logical CPUs in the first
series and 5.26 in the repeat, including 0.15 and 2.20 on CPUs 0–5.
Linux CPU pressure (`some`) rose from 0.9% to 6.3%. The general variant
ran only under the heavier load.

## Reproduction

The builds used the [regular configuration](../../../../../doc/native-threads.md#build),
GCC 13.3 with `-g -O2` and R's reference BLAS on Linux x86-64 (Intel
Core i7-8700K). Each variant's `libR.so` used the same launcher and
standard packages. Run the [benchmark](../../../map-benchmark.R) once
per build and width in each round, using a fresh process.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
taskset -c 0-5 "$Rscript" --vanilla tests/native-thread/map-benchmark.R \
  "$width" full write_scalar write_list
```

The initial series ran six rounds starting with `control`, `s4`, `direct`,
`both`. The repeat ran 12 starting with `s4`, `both`, `general`. Run all
builds at width 2, then at 5. Reverse the entire order on even rounds
and rotate the starting build forward one place after each pair of rounds.

The [recorded runs](rounds.csv) follow execution order. Each contributes
the median of seven warm samples and one sample per continuous phase.
Wall and CPU milliseconds cover the whole sample. CPU includes all
threads. The [paired comparisons](paired.csv) divide each variant's time
by its reference in the same series, round and width. They give medians,
quartiles and counts of lower and equal times. CPU comparisons use
integer milliseconds.

The [summary](summary.csv) gives medians across processes and unscaled
median absolute deviations. Microseconds per write divide the full map
time by 4,096, including dispatch and final reads. Empty fields indicate
unavailable measurements. There were GC pauses in 240 of 1,680 warm
samples, no automatic collections in either continuous phase and no
worker collections.

## Session request flags

The pool mutex already orders submissions, cancellations and replies.
Using release stores for the queue and job flags removed locked exchanges
on this x86-64 build. Workers still check for a reply under the mutex.

For this separate trial, use `2f5fee1030` as `control` and apply only
`6fe9b4230a` for `release`. Both series used the command and pairing
method above for 12 rounds starting with `control`, `release`. Every map
sent 4,096 session requests. The [runs](queue-rounds.csv) include all
96 processes. Cells give median [paired ratios](queue-paired.csv) of
`release` to `control` for **warm / drop / keep**.

| Series | Time | Scalar, 2 | List, 2 | Scalar, 5 | List, 5 |
|---|---|---:|---:|---:|---:|
| Busy | Wall | 0.941 / 0.994 / 0.999 | 0.934 / 0.982 / 0.956 | 0.829 / 0.886 / 0.859 | 0.936 / 0.896 / 1.060 |
| Busy | CPU | 0.940 / 0.987 / 0.950 | 0.936 / 0.955 / 0.953 | 0.871 / 0.904 / 0.948 | 0.918 / 0.930 / 1.035 |
| Quiet | Wall | 0.904 / 0.918 / 0.921 | 0.927 / 0.921 / 0.928 | 0.925 / 0.926 / 0.926 | 0.987 / 0.983 / 0.974 |
| Quiet | CPU | 0.889 / 0.916 / 0.917 | 0.933 / 0.924 / 0.929 | 0.917 / 0.933 / 0.932 | 1.000 / 0.984 / 0.974 |

Other work averaged 4.365 of the six selected CPUs in the busy series
and 0.047 in the quiet repeat. Host CPU pressure was 27.1% and 0.7%,
respectively. In the busy series the interquartile range included one
in all 12 wall time comparisons.

In the quiet repeat the median paired wall time fell by 7–10% for
scalar writes. In drop, `release` took less wall and CPU time in all
12 scalar pairs at each width. List writes improved less at five
workers. Their warm wall time ratios had an interquartile range of
0.956–1.017 and the median CPU ratio was 1.000.

A [later experiment](signals.md) varied the placement of the request
and progress flags.
