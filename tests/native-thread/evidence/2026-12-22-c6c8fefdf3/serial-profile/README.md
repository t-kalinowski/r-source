# Where serial R spends the extra time

These [matched builds](../README.md) run ordinary R code in a fresh
process, before any call to `background()` or `mtlapply()`. In the CSVs
`stock` is R 4.6.2 at `e85781e32c`, `current` is the fork at `c6c8fefdf3`
and `off` is the same fork with the native thread backend compiled out.
The three builds used GCC 13.3 with `-g -O2` on Linux x86-64.

| Workload | Stock ms | Fork ms | Stock instructions, billions | Fork | Backend off |
| --- | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | 309 | 414.5 | 3.678 | 4.765 | 3.580 |
| Closures | 264 | 350 | 2.985 | 3.903 | 3.064 |
| Allocations | 200.5 | 281.5 | 2.209 | 2.816 | 2.256 |
| Vector math | 226 | 220.5 | 2.116 | 2.114 | 2.112 |
| Environment lookup | 222.5 | 193 | 3.165 | 2.756 | 2.150 |

Times are the [native medians](../serial/serial-comparison.json) over
14 warmed observations per build. [Callgrind](instructions.csv) counted
one warmed invocation of each workload separately. Instruction counts
and elapsed time measure different things.

## What changed

The same C code can now run in the session or a worker. A read or
write of the bytecode stack top has to select the right storage.
Allocators select a heap. Setters check whether an object belongs
to that heap before changing references. Even when all those decisions
go the same way, the compiled code still does the checks.

* In the three-million-iteration loop, `bcEval_loop` alone executed
  351 million extra instructions. The `%%` operation builds argument
  lists. Six million calls to `CONS_NR` added another 144 million
  instructions in that function.
* Checking for pending garbage collection in `CONS_NR` and
  `Rf_allocVector3` accounted for nine million calls to the dynamic
  thread-local storage resolver. The resolver itself cost 108 million
  instructions. The actual collector ran fewer instructions than in
  stock R when `RunGenCollect` and `R_gc_internal` are counted together.
* In the closure and allocation cases the cost is distributed across
  evaluator entry, frame lookup, list construction, setters and the
  resolver. In the closure case `SETCAR` and `SETCDR` together cost
  73 million more instructions. The resolver added 102 million.
* Across all three cases `R_live_service` and `R_thread_run_polled_events`
  together accounted for under 0.01% of each call. The two pthread
  mutex routines used the same 78 instructions in each build.
* The vector case spends most of its time inside numerical kernels.
  In the lookup loop the fork avoids much of stock R's work translating
  and installing the name in `e$x`. That saving outweighs the extra
  instructions in the bytecode loop.

[Exclusive instructions](functions.csv) combine locations for the same
compiled function, including code inlined from headers. They exclude
callees. A row is shown if any build reached ten million instructions,
plus the polling and mutex rows. The remainder is grouped as `other`.
Inlining, tail calls and identical-code folding can move costs between
rows. For example, stock `SET_PRENV` jumps to `SET_HASHTAB` in this
build. The fork's `R_internal_dataptr` accounts for the same instructions
as stock `DATAPTR` in the arithmetic loop.

## Native sampling

A separate run sampled the instruction pointer in the warmed calls on
CPU 3 with a monotonic timer and `SIGPROF`. The interval varied from
about 150 to 159 microseconds across 13 repetitions. The samples exclude
startup, warmup, explicit GC between runs and result checks. The
[sample counts](samples.csv) show functions with at least 200 samples in
any build, with other small functions grouped. PCs outside identified
`libR` symbols are grouped with the procedure linkage table. The native
profile combines `DATAPTR` with `R_internal_dataptr` and `R_gc_internal`
with `RunGenCollect`.

Multiplying sample share by [mean observed duration](sampling.csv) puts
about 34 ms of the arithmetic gap in `bcEval_loop` and 21 ms in
`CONS_NR`. These are estimates. Sampling perturbs timing. Use the
unsampled medians above for end-to-end comparisons.

## Repeat the instruction profile

Use the configure options in the [matched build instructions](../README.md).
For the diagnostic control only, set `r_cv_header_glibc2=no` when running
configure. This also disables `HAVE_GLIBC2` in the date/time code.
With Valgrind 3.22 and its headers installed, start in
`tests/native-thread` on the branch containing the profiling driver.
Set `stock`, `current` and `off` to absolute build paths.

```sh
driver=$PWD/baseline.R
work=$(mktemp -d)
cp evidence/examples/region.c "$work"
cd "$work"
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 TZ=UTC
"$stock/bin/R" CMD SHLIB region.c
profile_serial() {
    label=$1
    build=$2
    for case in arithmetic_loop closures allocations vector_arithmetic environment_lookup
    do
        out="$label-$case.cg"
        "$build/bin/R" -d "valgrind --tool=callgrind --instr-atstart=no --dump-instr=yes --collect-jumps=yes --callgrind-out-file=$out" \
            --vanilla --slave -f "$driver" --args --callgrind "$case"
        callgrind_annotate --auto=no --threshold=100 "$out" > "$out.txt"
    done
}
profile_serial stock "$stock"
profile_serial current "$current"
profile_serial off "$off"
```

The markers bracket one call after two warmups. The driver checks the
answer on each pass. Allocator state and GC timing can change the totals
slightly between processes.
