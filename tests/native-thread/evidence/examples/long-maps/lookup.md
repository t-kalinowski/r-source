# What does a worker do when it sees list()?

This experiment used `bd8c3c0f12`. The [shared lookup
measurements](shared-lookup.md) show what changed when workers could
populate the same cache as the session.

Both interpreters use lexical scope. For a value, the first binding
wins. A call keeps looking past non-functions. With `list <- 42`,
`list` evaluates to 42 and `list(1)` can still call the base function.

In R 4.6.2, once the search reaches `.GlobalEnv`, `findFun3()` can
use a flag on the symbol indicating that its visible binding is in
base. It reads the current value. The baseline fork sent workers into
`R_live_lookup()` at the first shared environment, before that check.
They searched each frame again.

In a trace of 15 compiled calls, the session used the flag 15 times.
The workers saw it set 15 times and examined 135 shared frames. Each
search included `.GlobalEnv`, six attached packages, `Autoloads` and
base. The bytecode also read base directly twice per call, once to
check the visible function and once to get the builtin.

## Make both interpreters walk the frames

We selected R's existing frame loop for function lookup in a separate
build (`walk`). The worker still took its usual path. The session did
nearly as much work as the worker on this loop.

| Build | Session | One worker | Five workers |
| --- | ---: | ---: | ---: |
| Baseline | 166.38 ms | 223.71 ms | 50.03 ms |
| Both walk the frames | 217.12 ms | 221.67 ms | 49.45 ms |

In a shorter run, the session went from 132.60 to 172.70 million
[instructions](lookup-instructions.csv). The extra 40.10 million
came from `findFun3()` and `findVarInFrame3()`. One worker used
184.36 and 184.18 million respectively, counting the caller too.

## Let workers read R's existing flag

A second experiment (`calls`) used the flag when an ordinary function
search started in `.GlobalEnv` and the worker already had permission to
read. It also handled direct base reads of permanent primitives without
going through the full search. Workers always read the current binding.
They never populated the cache.

[Running the map first](lookup-order.csv) changed the conclusion.
The flag was clear on both the first and second worker-only maps.
Resolving `list()` once in the session set it. Masking and removing
the name cleared it again. We varied the flag independently of pool
startup by doing this outside the timed region.

| Build and prior lookup | One worker | Five workers |
| --- | ---: | ---: |
| Baseline, flag clear | 223.21 ms | 50.04 ms |
| Baseline, flag set | 223.74 ms | 50.26 ms |
| Experiment, flag clear | 228.16 ms | 51.38 ms |
| Experiment, flag set | 163.70 ms | 37.26 ms |

The experiment helped only when R already knew the location. A serial
baseline run first can give workers this advantage. In the
[separate comparison](lookup-times.csv) with that baseline, the session
took 166.99 ms and one worker took 163.91 ms. For a loop reading an
ordinary global variable, one worker took 44.83 ms in the baseline
and 44.68 ms in the experiment. Five workers took 9.82 and 9.78 ms
respectively for 2,000 bootstrap resamples.

## Which operations need the session?

All 235 measured five-worker list maps counted 2,949,305 shared operations and
zero session requests. While the session waits, ordinary reads proceed
locally. Before changing the tables or collecting objects, the session
waits for readers to finish and accounts for the references they hold.

A separate test ran a background job that read a global 2,000 times.
With an immediate `wait(job)`, all 2,002 operations ran on the worker.
With the caller running `while (!resolved(job)) thread_poll()`, all
2,002 went through the session. This happened in five runs each. The
current implementation treats a running caller as a possible writer.
There was no assignment to that global during either test.

## Reproduction notes

We used the Linux x86-64 package tree at `bd8c3c0f12` on a six-core
i7-8700K, substituting each build's unstripped `libR`. The list loop
allocates `list(i, i + 1L)` and
sums the two elements for 60 inputs of 16,384 iterations. One worker
runs one nested `lapply()` in the same five-worker pool. Instruction
counts use 1,024 iterations per input and Callgrind 3.22.0 with
`MALLOC_MMAP_THRESHOLD_=1`. Elapsed times use the default allocator.
We checked each result against its expected value.

The timing files report medians. The first series (`data`), frame
walk (`walktimes`) and order comparison used four rounds in each of
four fresh sessions per build. The second series (`followup`) used
three rounds in each of five sessions per build. Each excluded a warmup.
The paired changes use matching runs and rounds against `ref`.

* `shared` checked the flag during each shared search.
* `base` shortened only the direct base reads of permanent primitives.
* `quick` combined the two checks and repeated the flag test on misses.
* `single` checked once on entry to a direct map read.
* `calls` limited the shortcut to function calls on those reads.
* `plain` put the same function check in the common shared reader.

These were disposable builds. The last four passed all 119 checks in
the native-thread suite. Separate R checks covered lexical shadowing,
non-functions, attaching and detaching a mask, frame-only lookup and
rebinding within one map call.
