# Checking for an inherited pool

At `068785bb5a`, a two-input map normally called `getpid()` twice.
Submitting and waiting for a future took three calls. A separate
instrumented run at width two measured about 0.97 µs in these
checks per map and 1.42 µs per future. This includes clock overhead.
The cost depends on the host.

The [runtime](../../../../../../src/main/threads.c) change in
`a2e6be51bf` registers a child handler at pool startup. A standard
`fork()` marks the inherited pool in the child. The session can check
that flag without asking for its PID. A child forked before startup
can still start a pool. Resuming R in a child created by `_Fork()` or
a direct system call that skips these handlers is unsupported.

## Calls without probes

[Eight rounds](ordinary.csv) compared the marker with the original.
Cells show median **marker / original** wall time ratios paired by
round and width. Each process supplied a median per phase. First
includes pool startup at widths two and five. Idle follows a 100 ms
sleep. Warm measures one call and burst measures 40. Continuous
loops keep the last answer (drop) or all answers (keep).

| Operation | Width | First | Idle | Warm | Burst | Drop | Keep |
|---|---:|---:|---:|---:|---:|---:|---:|
| Two identities | 2 | 1.005 | 0.971 | 0.784 | 0.934 | 0.852 | 0.893 |
| Two identities | 5 | 1.065 | 1.021 | 0.697 | 0.926 | 0.874 | 0.876 |
| 200 increments | 2 | — | 0.978 | 0.960 | 0.959 | 1.005 | 0.993 |
| 200 increments | 5 | — | 1.031 | 0.955 | 0.937 | 1.003 | 0.999 |
| Future and wait | 1 | — | 0.986 | 0.800 | 0.808 | 0.769 | 0.830 |
| Future and wait | 2 | — | 0.980 | 1.191 | 0.855 | 0.810 | 0.813 |
| Future and wait | 5 | — | 0.996 | 1.013 | 0.831 | 0.812 | 0.850 |
| 128 futures | 1 | — | — | 0.708 | — | 0.721 | 0.741 |
| 128 futures | 2 | — | — | 0.706 | — | 0.708 | 0.713 |
| 128 futures | 5 | — | — | 0.636 | — | 0.730 | 0.729 |
| Scalar writes | 2 | — | — | 0.882 | — | 0.844 | 0.856 |
| Scalar writes | 5 | — | — | 0.913 | — | 0.943 | 0.936 |
| List writes | 2 | — | — | 0.801 | — | 0.817 | 0.826 |
| List writes | 5 | — | — | 1.000 | — | 0.986 | 0.983 |

At width two, drop medians fell from 8.16 to 7.09 µs per two-input map
and 5.96 to 4.79 µs per future and wait. All 48 continuous future pairs
and all 72 batch pairs favored the marker. A single warm future at
width two took 19% longer. The median absolute deviation of that ratio
was 0.377. Continuous 200-input maps and five-worker list writes
changed little.

## A control for the change in layout

Importing `__register_atfork` moved `bcEval_loop` by 16 bytes. In
[six more rounds](arithmetic.csv) we added a third build. It registered
a child handler, set the saved PID to −1 in the child and retained all
PID checks. The hook and marker builds placed the bytecode interpreter,
`Rf_eval`, `R_CheckUserInterrupt` and `do_lapply` at the same addresses.
Other functions moved.

Against the [hook alone](relative.csv), the marker was faster in 24/24
continuous map pairs on two inputs, 23/24 future pairs and 22/24 scalar
write pairs across widths two and five. First maps were 11% and 8%
slower. Against the original, warm two-input ratios rose to 1.174
and 1.169, reversing the first series.

Serial balanced and uneven arithmetic took 8–11% longer with the marker
than with the original. The hook alone showed a similar slowdown.
Paired serial ratios against the hook were within 1% of one for each
phase. Uneven arithmetic at width two took longer with the marker in
all 18 pairs against the original. At width five it was 3.4% slower
in drop and 2.5% slower in keep even against the hook. These results
support the marker for repeated small jobs. They leave the arithmetic
slowdown unresolved.

## Reproduction

Use [regular shared builds](../../../../../../doc/native-threads.md#build)
at `068785bb5a`. Apply the marker or hook changes independently to
`threads.c`. We used GCC 13.3 with `-g -O2` and reference BLAS on an
i7-8700K, reusing all other objects. Run the
[benchmark](../../../../map-benchmark.R) with `Rscript --vanilla` on
CPUs 0–5, limiting OpenBLAS and OpenMP to one thread each. Launch a
fresh process for each width and library. Pass the width before `full`.

- Run `full identity increment future batch write_scalar write_list` at
  widths 1, 2 and 5 with original then marker. Width one runs maps on
  the caller and uses a worker for futures.
- Run `full identity balanced uneven future write_scalar` at widths 0,
  2 and 5 with original, hook and marker. Width zero uses `lapply()`.
- Rotate the first build every two rounds and reverse the entire launch
  order on even rounds. `control` is the original and `candidate` the
  marker. Times in the CSVs are µs per call. `mad` is unscaled.

Both original and marker passed 49 focused checks apiece in regular,
ASan and TSan builds. The [fork scenario](../../../../lifecycle.R) as
of `a2e6be51bf` also passed in all six. Later checks of the descriptor
and active jobs exposed problems in both builds. The measurements
archive contains the exact patches, scripts, launch order, samples
and verification in `session/`.
## Checking descendant shutdown

The [nested fork check](fork.R) runs the pool APIs before and after
`fork()`. In the nested child it uses `parallel::mclapply()` with
explicit cleanup after collecting both values. A small
[supervisor](reap.py) waits for the process and every descendant to exit.

```sh
python3 -B tests/native-thread/evidence/runtime-redesign/dispatch/process/reap.py \
    "$BUILD/bin/Rscript" --vanilla \
    tests/native-thread/evidence/runtime-redesign/dispatch/process/fork.R
```

The earlier nested `mcparallel()` fixture returned the expected values
under TSan but left a grandchild waiting to exit. The supervisor
reproduced that failure and cleaned up its test process group. The
revised fixture passed in regular, ASan and TSan runs, including the
supervisor's final `All R descendants exited` check. The R runtime and
the `parallel` package are unchanged by this fixture correction.
