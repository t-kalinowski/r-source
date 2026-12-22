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

## Where did the time go?

The [original profile](../2026-12-22-c6c8fefdf3/serial-profile/README.md)
and the [comparison of adjacent revisions](../2026-12-22-8df4218898/history.md)
trace the initial regression. The session paid for selecting its
stack and accessing thread-local state on every iteration. In the
preview, user and system CPU time accounted for the full elapsed
time of the three slower workloads. Event polling and worker service
together accounted for less than 0.01% of the instructions.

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

## What remains

In the closure test, `Rf_eval` still ran 48 million more instructions
than stock. Updating list cells in `SETCAR` cost another 43.5 million,
and updating the environment and value of promises in `SET_PRENV`
and `SET_PRVALUE` cost 69 million extra between them. Function
boundaries vary with inlining. The [serial-only controls](../2026-12-22-8df4218898/README.md#isolating-the-remaining-overhead)
show how much of the gap would disappear if the compiler could assume
session ownership throughout. Such a build cannot run workers safely.

A further experiment could finish a forced promise in one operation
when the evaluator still owns it. It must keep the publication check
after evaluating the expression. A default argument can publish its
own frame, and evaluation can switch the worker to the session heap.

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
```

The [raw CSVs](serial/) retain the timing rows from each log before
the session information. For instruction counts follow the
[Callgrind instructions](../2026-12-22-c6c8fefdf3/serial-profile/README.md#repeat-the-instruction-profile)
for each revision using the same `baseline.R`.
