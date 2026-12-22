# Serial R before and after the interpreter changes

The [allocator follow-up](../2026-12-22-0a1e91c538/README.md)
continues this study with two further changes to reference updates
and object initialization.

The overhead was present in the instructions executed by the session.
The [original profile](../2026-12-22-c6c8fefdf3/serial-profile/README.md)
shows how often a single arithmetic loop selected interpreter state,
looked up a thread-local counter and built argument lists. The cost was
there even in a fresh process with no workers. Compiling out the backend
brought the three slow cases close to stock.

The [revision comparison](history.md) separates two changes. Making
the execution context and protection stack depend on the caller added
55 ms to the arithmetic loop. Unifying the evaluator and allocator
added another 41.5 ms in that timing series.

## Elapsed time

| Workload | Stock ms | Before ms | After ms | Four idle workers ms | Before vs stock | After vs stock |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Arithmetic loop | 307.5 | 418.5 | 322 | 328 | +36.1% | +4.7% |
| Closures | 266 | 348.5 | 305 | 308 | +31.0% | +14.7% |
| Allocations | 200 | 279 | 225.5 | 226.5 | +39.5% | +12.8% |
| Vector arithmetic | 226 | 218 | 224 | 231 | −3.5% | −0.9% |
| Environment lookup | 219 | 193 | 172 | 171 | −11.9% | −21.5% |

Each cell is the median of [14 warmed calls](serial.csv) across two fresh
processes. Stock is R 4.6.2 at `e85781e32c`, before is `c6c8fefdf3` and
after is `8df4218898`. Only the last timing column starts a pool. All
280 results matched. This run closed 87% of the arithmetic time gap,
53% of the closure gap and 68% of the allocation gap. Small changes can
be noise. The vector workload varied by a few milliseconds and remained
close to stock.

Before the changes, the median process CPU times for arithmetic,
closures and allocation were 418.5, 348.5 and 279 ms. These matched
the corresponding elapsed medians to the millisecond.

## Where the extra instructions went

[Callgrind](instructions.csv) counted a single warmed call per workload
and build, separately from the elapsed times. The arithmetic loop fell
from 4.765 to 4.115 billion instructions. Stock took 3.678 billion.
Closures fell from 3.903 to 3.584 billion and allocations from 2.816
to 2.576 billion. These counts measure work. They exclude time spent waiting.

The [intermediate profiles](stages.csv) follow the commits in order.
The session and workers still run the same evaluator.

| Stage | Revision | Change |
| --- | --- | --- |
| before | `c6c8fefdf3` | Original unified interpreter |
| state | `5cd2a10f03` | Keep the common session path together. Access the pending GC and evaluator counters at fixed offsets in thread-local storage. |
| stack | `8147056777` | Select the address of the bytecode stack top once on evaluator entry. Continue to read and write the live top across callbacks. |
| frame | `31f5cdfb98` | Reuse the ordinary frame search once the caller has handled shared and global frames. All binding lookups remain dynamic. |
| references | `1e1280ceb5` | Check ownership once for an immediate reference count update. Borrowed values still read as maximally shared. |
| after | `8df4218898` | Keep primitive lookup, attribute access and vector reuse inline even with the additional worker paths. |

* In the arithmetic loop, the bytecode evaluator went from 1,788 to
  1,515 million instructions. Selecting the stack address once saved
  192 million instructions across the call.
* The dynamic thread-local resolver went from 108 million instructions
  to 36 in arithmetic and from 102 million to 60 in closures. Allocations
  went from 79 million to 2.4 million in the resolver.
* The frame change saved 117 million instructions in the closure workload
  and 80 million in the allocation workload. The reference count change
  alone increased total instructions by 0.4–0.7% in these three workloads.
  Individual changes interact with compiler inlining and code layout.
* The event and worker service functions together accounted for less
  than 0.01% of each of these three workloads. The two pthread mutex
  functions took 78 instructions combined in each build.

## What remains

In the arithmetic loop, `i %% 97L` builds six million argument cells.
`CONS_NR` still takes 354 million instructions against 216 million in
stock R. In the closure test, `SETCAR` costs 62 million more instructions,
`Rf_eval` costs 48 million more and `SET_PRVALUE` costs 38 million more.
They still have to select the right heap, update references or account
for changes to shared promises.

The [function counts](functions.csv) are exclusive. They include inlined
work and group small functions into `other`. Compiler choices move costs
between rows. For example, the local frame search now appears in
`R_findVar` and `Rf_findFun3`. Use whole-call totals to compare builds.

## Isolating the remaining overhead

In a separate [diagnostic comparison](controls.csv), the compiler
could assume session execution in selected source files. Those builds
were only used for serial profiling. They cannot run workers safely.

| Files with the session assumption | Arithmetic, millions | Closures, millions | Allocation, millions |
| --- | ---: | ---: | ---: |
| None, optimized fork | 4,115 | 3,584 | 2,576 |
| `memory.c` | 3,935 | 3,393 | 2,431 |
| `eval.c` and `context.c` | 3,824 | 3,394 | 2,477 |
| All 19 files below | 3,551 | 3,080 | 2,259 |
| Stock R | 3,678 | 2,985 | 2,209 |

The allocator and setters in `memory.c` account for about 191 million
instructions in the remaining closure gap. The evaluator and context
files account for another 191 million in a separate comparison. The
[function counts](controls-functions.csv) include changes to inlining,
so the savings need not add up. With the assumption across all 19
files, the counts are within 3.5% of stock on all three workloads.

For each control we recompiled the selected files from `8df4218898`
with `R_live` and `R_live_heap` treated as constant null pointers and
relinked with the remaining objects unchanged. We used the same
profiling driver as above. The broadest control covered `eval`, `memory`,
`inlined`, `envir`, `context`, `arithmetic`, `apply`, `attrib`, `coerce`,
`match`, `builtin`, `summary`, `duplicate`, `seq`, `subset`, `util`,
`objects`, `altclasses` and `array` in `src/main`. The `off` column
comes from the earlier build with threading disabled altogether.

## Effect on a parallel bootstrap

The [same 200 resamples](../examples/README.md#instruction-counts)
also took fewer instructions on workers. Each row is the middle
process total from [three runs](bootstrap.csv). Width one executes the
map in the session. The single-worker control submits the entire
`lapply()` as one item.

| Execution | Before | After | After vs width one |
| --- | ---: | ---: | ---: |
| Width one | 41,368,308 | 39,997,908 | — |
| One actual worker | 44,362,889 | 42,472,439 | +6.19% |
| Two workers | 44,200,545 | 42,400,259 | +6.01% |
| Three workers | 44,242,157 | 42,425,541 | +6.07% |
| Four workers | 44,325,726 | 42,489,683 | +6.23% |
| Five workers | 44,341,508 | 42,523,197 | +6.31% |

At five workers the gap to width one fell from 7.19% to 6.31%.
The [function counts](bootstrap-functions.csv) show 776,045 instructions
in `R_live_lookup`, 244,200 in `R_live_search_binding` and 161,125 in
`record_root`. Even a single worker looks up shared bindings and keeps
the returned objects alive.

## Validation

On Linux x86-64 the development build passed 125 checks and the
extracted Ubuntu installer passed 123. All 122 core R scripts passed
under AddressSanitizer and again under ThreadSanitizer. Nine focused
Memcheck cases reported zero errors. Concurrent readers and garbage
collection ran through 17,920 binding replacements.

Upstream `make check-all` passed offline with local documentation
indexes. All 29 packages reported `OK`. The test and installer builds
had identical `libR.so` executable sections. Live internet behavior
remains untested. Both minimal builds, with threading enabled and
disabled, preserved all 42 installed headers and 1,256 stock exports.

The [package checks](../../compatibility/README.md) ran against the
extracted `0.1.3-pre.8df4218898` installer. All 2,218 results matched
stock byte for byte using the same read-only package library. All
200 saved stock results, 2,949 registrations and 141 native file
hashes matched. The test covers one operation per package. The same
[26 exclusions](../../compatibility/repeat-exclusions.csv) apply only to
repeated jobs. The installer SHA-256 was
`ed037971da088128cb261b843a5f22a20aef6559174b05f794b8d3b3dbb90fae`.

An additional `--enable-strict-barrier` build passed 120 of the 122
scripts. Both exceptions also occurred on the preview. The bounds
check on a custom integer seed invokes its length method once in
[`live-access.R`](../../live-access.R). The debug collector forces full
collections where [`live-generations.R`](../../live-generations.R)
expects a young collection. Both tests passed in the normal builds
with their original assertions.

## Repeat the measurements

Use the [matched build instructions](../2026-12-22-c6c8fefdf3/README.md#reproduce)
for each revision. These measurements used GCC 13.3 with `-g -O2` and
the bundled BLAS and LAPACK on Ubuntu 24.04 x86-64, with one logical
CPU per physical core of an i7-8700K. Run from `tests/native-thread` in
the optimized tree on an otherwise idle host. Set the three variables
to absolute build directories.

```sh
export TZ=UTC OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
measure_serial() {
    build=$1
    shift
    taskset -c 0-5 "$build/bin/Rscript" --vanilla baseline.R "$@"
}
measure_serial "$stock"   > stock-1.log
measure_serial "$before"  > before-1.log
measure_serial "$after"   > after-1.log
measure_serial "$after" 4 > idle-1.log
measure_serial "$after" 4 > idle-2.log
measure_serial "$after"   > after-2.log
measure_serial "$before"  > before-2.log
measure_serial "$stock"   > stock-2.log
```

Each log starts with CSV records in seconds. The combined file gives
milliseconds. For the [instruction profile](../2026-12-22-c6c8fefdf3/serial-profile/README.md#repeat-the-instruction-profile),
use the same driver for every revision. The intermediate profiles use
each revision's `libR.so` with the original fork's unchanged R library.

To repeat the bootstrap profile, copy [region.R](../examples/region.R)
into the directory containing `region.so` from those instructions.
Run the following for each build.

```sh
for i in 1 2 3
do
    for mode in 1 worker 2 3 4 5
    do
        out="boot-$mode-$i.cg"
        "$build/bin/R" -d "valgrind --tool=callgrind --fair-sched=yes --instr-atstart=no --separate-threads=yes --callgrind-out-file=$out" \
            --vanilla --slave -f region.R --args boot "$mode"
        grep '^totals:' "$out"-*
    done
done
```

The first thread is the session. Add all thread totals and compare
the sum to Callgrind's process total. An idle thread can report zero.
