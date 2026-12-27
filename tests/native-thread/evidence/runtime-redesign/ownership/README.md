# Ownership cost probe

This directory preserves prepared measurement tooling. The final comparison has not run, and there are no measurements here for the current runtime.

`ownership.c` uses the public C API to time integer reads, private list reads, reads from a supplied list, integer writes, list writes and short vector allocations. It records CPU time on the calling OS thread. These intervals exclude submission, waiting and result publication.

`ownership.R` runs the native routine on the session or a worker. It warms the routine once and collects before each recorded invocation. Worker samples require one concurrent native call with no promotion, host call, exclusive access or private collection. Every invocation checks its values and verifies that the supplied list is unchanged.

Build the fixture once with pristine R 4.6.2 and reuse that exact shared library with every interpreter. From the repository root, set `R_STOCK` and `R_BUILD` to the absolute paths of the stock and threaded build directories, then run the following in a fresh scratch directory.

```sh
probe_source="$PWD/tests/native-thread/evidence/runtime-redesign/ownership"
probe_work=$(mktemp -d)
cp "$probe_source/ownership.c" "$probe_source/ownership.R" "$probe_work/"
cd "$probe_work"
"$R_STOCK/bin/R" CMD SHLIB ownership.c
export R_PROFILE_USER=/dev/null R_ENVIRON_USER=/dev/null
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
taskset -c 3 "$R_STOCK/bin/Rscript" --vanilla ownership.R session 1048576 5 > stock-session.csv
taskset -c 3 "$R_BUILD/bin/Rscript" --vanilla ownership.R session 1048576 5 > build-session.csv
taskset -c 3 "$R_BUILD/bin/Rscript" --vanilla ownership.R worker 1048576 5 > build-worker.csv
```

Each CSV has six operations for each of five samples. The first five operations run 1,048,576 iterations. The allocation operation creates 4,096 two-element integer vectors. Divide `cpu_ns` by `count` to obtain nanoseconds per operation.

Before using these timings as evidence, complete six rounds with fresh processes and reverse the entire build order on alternate rounds. Compare the baseline at `e898f6b99e`, the coordinated collector and allocation retirement stages, the previous runtime at `a10bc7ef5e` and the selected revision. Record source revisions, library hashes, compiler flags and CPU placement. Keep session and worker results separate, verify every CSV and report paired variation. Run this study separately from builds and other measurements. The probe does not establish wall-time improvements for whole maps or sustained workloads through automatic collection.
