# Serial R after the allocator changes

The original slowdown came from work done on the CPU even when the
pool was empty. A single evaluator needs to find its own stack and
heap, and to check ownership before changing references. Those checks
ran millions of times inside ordinary R loops. We moved decisions out
of the loops where the answer stays constant.

## Before any workers start

| Workload | Stock ms | No pool ms | Four idle ms | Preview vs stock | Now vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | 308.5 | 311.5 | 308 | +34.1% | +1.0% |
| Closures | 265.5 | 293 | 291.5 | +32.6% | +10.4% |
| Allocations | 202.5 | 223 | 225.5 | +40.4% | +10.1% |
| Vector arithmetic | 235 | 224 | 225 | −2.4% | −4.7% |
| Environment lookup | 229.5 | 171 | 171.5 | −13.3% | −25.5% |

Stock is R 4.6.2 at `e85781e32c`. The fork is `0a1e91c538`.
The three time columns give [medians](serial/serial-comparison.json)
of 14 warmed calls across two processes. All 210 results matched.
Starting four workers and leaving them idle changed the medians by
at most 1.2%. The last two columns compare each fork with the stock
run from the same measurement session. See the
[preview measurements](../2026-12-22-c6c8fefdf3/README.md) for
`c6c8fefdf3`. Small differences can be noise.

## Extracted Ubuntu installers

We also compared the two `.deb` builds with packaged stock R 4.6.2.
The stock package uses system BLAS and LAPACK. Both builds of the
fork include their own copies. Use the matched source builds above
to isolate the effect of the runtime changes.

| Workload | Stock ms | Preview ms | Now ms | Preview vs stock | Now vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | 309 | 416.5 | 314.5 | +34.8% | +1.8% |
| Closures | 254 | 379.5 | 287 | +49.4% | +13.0% |
| Allocations | 197.5 | 304.5 | 220 | +54.2% | +11.4% |
| Vector arithmetic | 225 | 225 | 230 | +0.0% | +2.2% |
| Environment lookup | 229.5 | 196.5 | 169 | −14.4% | −26.4% |

The [210 measurements](installed.csv) used the same offline Ubuntu
image and CPUs 0–5. We mounted each installation read-only at its
configured path and checked the loaded `libR.so` and R version.
We ran [baseline.R](../../baseline.R) without arguments in stock,
preview and optimized order, then in reverse. Each process measured
seven warmed calls per workload with no workers. All results matched.
The two optimized arithmetic medians were 311 and 328 ms.

To check the effect of scheduling and run order, we repeated the
comparison on CPU 3 alone in all six orders of the three builds.
Each median below covers 42 calls across six processes. All
[630 answers](pinned.csv) matched.

| Workload on CPU 3 | Stock ms | Preview ms | Now ms | Preview vs stock | Now vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | 303 | 416.5 | 312 | +37.5% | +3.0% |
| Closures | 254 | 379 | 287 | +49.2% | +13.0% |
| Allocations | 195.5 | 302 | 219 | +54.5% | +12.0% |
| Vector arithmetic | 224 | 225.5 | 236 | +0.7% | +5.4% |
| Environment lookup | 231.5 | 196 | 170 | −15.3% | −26.6% |

The optimized installer took 24–28% less time than the preview
on the first three workloads. Arithmetic medians across the six
processes ranged from 302 to 308 ms in stock R, 412 to 426 ms in
the preview and 310 to 317 ms now. Vector math went from a small
advantage on the matched builds to a small loss in both installer
comparisons.

### Why did vector arithmetic change direction?

The [instruction counts](builds.csv) for the optimized installer
fell by 15.6%, 10.8% and 10.7% relative to the preview on the first
three workloads. On vector arithmetic the three installers ran
within 0.1% of one another. The optimized fork used 2.114 billion
instructions for `sum(sin(x) * cos(x) + sqrt(x))`, including creation
of the five-million-element input. Stock used 2.116 billion.

In a [separate sampling run](vector-sampling.csv), the optimized
installer averaged 235.7 ms per call against 227.0 ms in stock R.
We estimate 90.4 vs 86.6 ms in the system math library and 40.7 vs
38.2 ms in R's `Rsqrt`. Using unrounded times, those two differences
account for 6.4 ms of the 8.6 ms gap. All three installers had the
same instruction sequence in `Rsqrt` apart from addresses. The profile
locates the difference but does not establish why the same work took
longer.

## Where did the time go?

The [original profile](../2026-12-22-c6c8fefdf3/serial-profile/README.md)
and the [comparison of adjacent revisions](../2026-12-22-8df4218898/history.md)
trace the initial regression. The session paid for selecting its
stack and accessing thread-local state on every iteration. Consider
the arithmetic benchmark.

```r
arithmetic_loop <- function() {
  s <- 0
  for (i in seq_len(3000000L)) s <- s + (i %% 97L)
  s
}
```

In a separate run changing only `libR.so`, making the execution
context and protection stack depend on the caller took this loop
from 291 to 346 ms. Sharing the evaluator and allocator across
interpreters raised it to 387.5 ms. By the preview, checking for
pending garbage collection while constructing arguments for `%%`
and allocating vectors called the thread-local address resolver
nine million times.

In the preview, user and system CPU time accounted for the full
elapsed time of the three slower workloads. Event polling and worker
service together accounted for less than 0.01% of the instructions.

[Callgrind](instructions.csv) counted the following millions of
instructions for one warmed invocation of each R workload.

| Workload | Stock | Preview | Interpreter | Stores | Headers |
| --- | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | 3,678.2 | 4,764.6 | 4,115.2 | 4,109.2 | 4,018.1 |
| Closures | 2,985.2 | 3,903.3 | 3,584.2 | 3,528.2 | 3,479.9 |
| Allocations | 2,209.4 | 2,815.5 | 2,576.1 | 2,546.7 | 2,507.9 |

* **Interpreter** at [`8df4218898`](../2026-12-22-8df4218898/README.md)
  selects the stack top's address once per evaluator entry. The top
  itself stays live across calls. Hot thread-local counters use fixed
  offsets. Frame lookup and reference updates avoid repeated ownership
  checks. Ordinary binding lookups are still dynamic.
* **Stores** at `a268dad3c9` checks for a native call before inspecting
  the session job count. The list setter keeps the old value for the
  reference update. The closure benchmark saved 56 million instructions.
* **Headers** at `0a1e91c538` initializes each new node's type,
  ownership and reference count together. In the arithmetic loop this
  saved 54 million instructions building argument lists for `%%` and
  36 million more allocating vectors.

The [exclusive counts](functions.csv) include inlined work. On the
arithmetic loop the bytecode evaluator fell from 1,788 to 1,515
million instructions and the dynamic thread-local resolver fell from
108 million to zero. Overall this loop ran 15.7% fewer instructions
than the preview and 9.2% more than stock. Elapsed time depends on
how the processor executes those instructions.

In the allocation benchmark the resolver went from 79.2 million
instructions to 2.4 million, or 0.10% of the new total. Callgrind's
caller report attributed 200,001 of its 200,002 calls to the
[duplication counter](../../../../src/main/duplicate.c) in
`Rf_shallow_duplicate`. That counter still uses the ordinary
thread-local storage model.

We also repeated the [native sampling experiment](../2026-12-22-c6c8fefdf3/serial-profile/README.md#native-sampling).
Multiplying each [sample share](samples.csv) by the
[mean sampled duration](sampling.csv) puts the arithmetic loop's time
in the bytecode evaluator at about 103 ms in stock R, 137 ms in the
preview and 104 ms now. Building argument cells in `CONS_NR` took about
23, 43 and 24 ms respectively. These are estimates from 13 calls per
build. Use the unsampled times above for comparisons.

## What remains

In the closure test, `Rf_eval` still ran 48 million more instructions
than stock. Updating list cells in `SETCAR` cost another 43.5 million.
The promise setters `SET_PRENV` and `SET_PRVALUE` accounted for about
42 million extra instructions. This comparison includes `SET_HASHTAB`
on both sides because stock R's compiled `SET_PRENV` jumps to it.
Stock R executed 27 million instructions in that shared function body.

How much of this work checks for workers reading a promise as it changes?

We recompiled selected files from `0a1e91c538` with one assumption
at a time. Each row gives [millions of instructions](residual.csv)
for the same warmed call. These diagnostic builds are unsafe for
workers. All the serial answers matched stock.

| Build or assumption | Arithmetic | Closures | Allocations |
| --- | ---: | ---: | ---: |
| Stock R | 3,678.2 | 2,985.2 | 2,209.4 |
| Optimized fork | 4,018.1 | 3,479.9 | 2,507.9 |
| No readers during promise updates | 4,018.1 | 3,456.4 | 2,498.7 |
| No borrowed objects | 3,964.1 | 3,349.4 | 2,424.7 |
| Session only in `memory.c` | 3,838.0 | 3,317.8 | 2,373.7 |
| Session only in `eval.c` and `context.c` | 3,727.1 | 3,289.4 | 2,408.7 |
| Session only in the other 16 files | 3,925.1 | 3,357.4 | 2,434.9 |
| Session only in all 19 files | 3,454.0 | 3,004.8 | 2,201.5 |

The promise check alone cost 23.5 million instructions in closures,
0.7% of the optimized total. Letting the compiler assume session
execution in the evaluator and context code saved 190.5 million
(5.5%). The same assumption in the allocator and setters saved
162.2 million (4.7%). Across all 19 files, closure and allocation
counts came within 1% of stock. The assumptions overlap and change
inlining, so the [function counts](residual-functions.csv) and
savings are specific to each build.

Stock `libR.so` exports `R_PPStackTop`, `R_BCNodeStackTop` and
`R_Visible` as ordinary data symbols. Changing them to thread-local
symbols would change the binary interface. The [interpreter state
selector](../../../../src/include/Rlive.h) keeps the original session
storage and points workers at their own fields. The bytecode change
shows where that choice can move out of a loop. The address stays
valid for one activation even as calls change the value stored there.

One next experiment is to finish a forced promise in one operation.
Its value, flags and environment could share an ownership check while
retaining the reference count and GC updates for both fields. The
check belongs **after** evaluating the expression. A default argument
can publish its own frame, and an interpreter can keep its stack while
switching heaps. Simply dropping the check would save little and could
break concurrent reads.

To repeat these controls, use the [same 19 source files](../2026-12-22-8df4218898/README.md#isolating-the-remaining-overhead)
and keep the remaining objects unchanged. For the first control,
expand `R_PROMISE_UPDATE(p, change)` to just the change in `eval.c`
and `memory.c`. For the second, treat `R_borrowed(x)` as false in
all 19 files. For each session-only control, treat `R_live` and
`R_live_heap` as null pointers in the indicated files.
An unmodified relink produced a byte-identical `libR.so`.

## Sensitivity to code placement

We [relinked identical object files](layout.csv) with 0, 16, 32, 48,
64 or 256 bytes of unused space immediately before `eval.o`. Each
placement ran the two compiled loops from [shared-benchmark.R](../../shared-benchmark.R)
at width one on CPU 3, three times after warmup in each of two fresh
processes. The second pass reversed the order. The two sets of objects
were the interpreter stage and a trial with the allocator changes in
`memory.c` and `context.c`.

For the allocator trial, moving the evaluator by 16 bytes changed
the explicit-argument median from 157.5 to 139.5 ms. In the earlier
interpreter, moving it by 48 bytes changed that median from 138.5
to 158 ms. The smaller [local and free-variable controls](../examples/region.R)
had identical instruction counts within each pair of placements.
Forcing 64-byte function alignment helped the argument loop but raised
the allocator trial's arithmetic median from 309.5 to 322 ms in a
separate test. We kept the default alignment.

## From one to five workers

Each cell below is the median elapsed time in milliseconds for five
warmed maps. Stock uses `lapply()`. At width one `mtlapply()` runs
in the session. At higher widths workers pull inputs from the map.

| Workload | Stock | 1 | 2 | 3 | 4 | 5 | Stock / 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Explicit argument | 165 | 160 | 88 | 60 | 46 | 37 | 4.46× |
| Lexical lookup | 614 | 582 | 219 | 149 | 117 | 91 | 6.75× |
| Allocation | 175 | 188 | 116 | 79 | 60 | 49 | 3.57× |
| Tiny maps | 3 | 4 | 4 | 3 | 4 | 3 | 1.00× |

The [raw samples](parallel/) include 345 observations. In the separate
test using 60 individual futures, all 75 timed batches recorded zero
requests to the session. The free-variable loop takes a different
lookup path on a worker. The 6.75× comparison with stock includes
that difference. The 1 ms timer limits comparisons of tiny maps.

## Website examples on matched builds

We reran [the examples](../../../../doc/native-threads-site/compare.R)
against stock R, the preview and the optimized fork with the same
compiler and BLAS settings. The homepage describes the packaged preview.
Here each time is the median of [15 warmed calls](examples.csv) in
milliseconds. The first three columns use `lapply()`. The numbered
columns use the optimized fork. The last column divides stock time
by the five-worker time before rounding.

| Workload | Stock | Preview | Now | 1 | 2 | 3 | 4 | 5 | Stock / 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| π, one map | 136.16 | 148.32 | 146.57 | 151.06 | 69.45 | 48.54 | 37.76 | 31.32 | 4.35× |
| π, 60 futures | 136.16 | 148.32 | 146.57 | 137.40 | 78.84 | 56.11 | 44.48 | 39.94 | 3.41× |
| Bootstrap | 3.86 | 5.08 | 4.31 | 4.58 | 2.93 | 2.07 | 1.60 | 1.36 | 2.84× |
| Compiled loops | 65.84 | 72.07 | 62.98 | 63.14 | 35.20 | 23.98 | 18.24 | 14.85 | 4.43× |
| Lexical lookup | 245.53 | 234.81 | 231.21 | 231.39 | 87.32 | 59.50 | 45.19 | 36.53 | 6.72× |
| Uneven work | 68.87 | 75.94 | 66.25 | 66.58 | 36.90 | 25.26 | 19.17 | 15.57 | 4.42× |
| Tiny maps | 3.09 | 4.32 | 3.63 | 3.66 | 3.98 | 3.46 | 3.25 | 3.37 | 0.92× |

The serial bootstrap took 15.2% less time than the preview. Its
five-worker median went the other way, from 1.311 to 1.357 ms
(+3.5%). The [instruction profile](boot.csv) for the same 200 draws
fell from 44.34 to 41.94 million at width five. Width one fell from
41.37 to 39.29 million. The gap between the two widths was 6.76%.
Submitting the full map to a single worker already cost 6.53% extra.
The [function counts](boot-functions.csv) include shared lookups and
keeping borrowed objects alive.

## Validation

On Ubuntu 24.04 x86-64 the development build passed 125 checks and
the extracted installer passed 123. All 122 R scripts passed under
AddressSanitizer and again under ThreadSanitizer. Nine focused
Memcheck runs reported zero errors. Concurrent readers and garbage
collection ran through 17,920 shared binding replacements.

Upstream `make check-all` passed offline with local repository
indexes. All 29 packages reported `OK`. The test build and installer
had identical `libR.so` executable sections. The run could not check
live internet behavior or every optional documentation link.

The extra `--enable-strict-barrier` build passed 120 of 122 scripts.
Both exceptions [also occurred on the preview](../2026-12-22-8df4218898/README.md#validation).
The bounds check in [the custom seed test](../../live-access.R)
called the length method once instead of zero times. The debug
collector made three full collections where [the generations test](../../live-generations.R)
expected young collections. Both tests passed in the normal builds
with their original assertions.

The [package study](../../compatibility/README.md) used the extracted
`4.6.2-0.1.3-pre.0a1e91c538` installer and a read-only library of
unmodified packages built for R 4.6.0. All 2,218 results matched
stock R 4.6.2 byte for byte. This covers one operation per package in
five scenarios for all 200 packages, plus two and five simultaneous
jobs for 174 packages. The [26 exclusions](../../compatibility/repeat-exclusions.csv)
apply only to those repeated jobs. The `callr` and `sass` examples
again warned about shared directories. Of the 200 individual worker
jobs, 44 ran without exclusive access, 41 resumed after host calls and
115 needed exclusive access to the session heap.

All 2,949 routine registrations and 141 native file hashes matched.
The installer retained all 1,258 stock exports. The internal
`R_FunTab` array grew as in the preview. None of the 102 ranked
native libraries imported it. Both minimal builds, with and without
the thread backend, preserved all 42 installed headers and 1,256
exports. Their debug ABI reports matched the corresponding preview
reports after normalizing source locations.

Both installers already require static thread-local storage in
`libR.so`. Its size stayed at 31,640 bytes in the two builds
(`readelf -lW`, TLS memory size `0x7b98`).

The installer SHA-256 was
`6832ccfc26ae061a74fd794e2a086cc211d9dacbc4a9d7c21fbbe6df37979fa1`.

## Reproduce

Use the [matched build settings](../2026-12-22-c6c8fefdf3/README.md#reproduce)
at the indicated revisions. This run used GCC 13.3 with `-g -O2`,
the bundled BLAS and LAPACK, Ubuntu 24.04 x86-64 and one hardware
thread per physical core on an Intel i7-8700K. Run from
`tests/native-thread` with absolute build paths on an idle host.

```sh
export TZ=UTC OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
taskset -c 0-5 python3 run-serial-comparison.py \
    "$stock/bin/Rscript" "$fork/bin/Rscript" --idle-workers 4 --output serial
taskset -c 0-5 python3 run-shared.py \
    "$stock/bin/Rscript" "$fork/bin/Rscript" parallel
taskset -c 0-5 "$stock/bin/Rscript" --vanilla \
    ../../doc/native-threads-site/compare.R --stock stock.csv
taskset -c 0-5 "$fork/bin/Rscript" --vanilla \
    ../../doc/native-threads-site/compare.R fork.csv
```

For the installer comparison, run
`taskset -c 0-5 "$prefix/bin/Rscript" --vanilla baseline.R` once
per installation in each order given above. Use the configured
prefix in a clean container with the corresponding installation
mounted at `/opt/R/4.6.2` for stock or `/opt/R/4.6.2-threads` for
either fork. The `after` rows denote the optimized installer.
For the six orders, use `taskset -c 3` and run each permutation of
stock, preview and optimized once.

We profiled the extracted binaries separately on the Ubuntu host,
setting `R_HOME` to `$prefix/lib/R` and using that tree's `bin/exec/R`
and `lib` directory. The [native sampling method](../2026-12-22-c6c8fefdf3/serial-profile/README.md#native-sampling)
used two processes per build and 13 timed vector calls per process
on CPU 3. The second pass reversed the first. For each process we
multiplied each function's sample fraction by the mean call duration,
then averaged those estimates across processes. We used the process
memory map to identify `libm.so.6` and the original symbol tables
from builds with byte-identical `.text` sections to identify
functions in the stripped fork installers.

Callgrind reported its `brk` segment limit in all six vector profiles.
The calls completed with matching results. We used these runs for
instruction counts only. The timing and sampling runs used native
executables outside Valgrind.

The [raw CSVs](serial/) retain the timing rows from each log before
the session information. For instruction counts follow the
[Callgrind instructions](../2026-12-22-c6c8fefdf3/serial-profile/README.md#repeat-the-instruction-profile)
for each revision using the same `baseline.R`. To see where the
thread-local resolver calls originate, run
`callgrind_annotate --tree=caller --auto=no --threshold=100`
on the corresponding Callgrind file.

For the website examples we ran three batches, rotating the last
build to the front after each batch. The starting order was stock,
preview and optimized. In the combined CSV, `before` is the preview,
`after` is the optimized build and width zero is `lapply()`. The
bootstrap profile uses [the same procedure](../2026-12-22-8df4218898/README.md#repeat-the-measurements)
as the preceding run, including the idle thread in the single-worker
control.
