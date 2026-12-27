# Option lookup at submission

With the default settings on this host, reusing option cells reduced the
median paired time for continuous submit-and-wait calls by 5–13% and for
serial two-input maps by 9%. For two-worker maps, the drop loop took 2%
longer and the keep loop took 2% less time.

The session looks up `threads`, `threads.native` and `threads.rng` in a
pairlist. The [change](../../../../../../src/main/options.c) reuses the
location of each option and remembers missing entries. The cache clears
after an option change or before collection. It also checks for replacement
of `.Options`. Submissions still validate the values and resolve native
handles. Workers and nested streams use the ordinary lookup path.

## Six paired rounds

Cells give medians of **cached / control** wall time within rounds.
The preamble found 72 options. Appending 0, 256 or 1,024 inert settings
gave 72, 328 or 1,096 before the benchmark added `threads`. The table
counts that last setting too. The two extensions are synthetic. We did
not sample option counts in package workloads.

| Options | Width | Operation | First | After idle | Warm | Drop | Keep |
|---:|---:|---|---:|---:|---:|---:|---:|
| 73 | 0 | Two inputs, lapply | 1.343 | 1.128 | 1.019 | 0.995 | 0.995 |
| 73 | 0 | One input, lapply | — | 0.936 | 1.036 | 0.993 | 0.982 |
| 73 | 1 | Map | 0.833 | 0.838 | 0.914 | 0.914 | 0.914 |
| 73 | 1 | Submit and wait | — | 0.953 | 1.071 | 0.886 | 0.874 |
| 73 | 2 | Map | 1.054 | 0.980 | 1.134 | 1.020 | 0.984 |
| 73 | 2 | Submit and wait | — | 0.975 | 0.892 | 0.947 | 0.948 |
| 329 | 2 | Map | 1.015 | 0.949 | 0.725 | 0.783 | 0.809 |
| 329 | 2 | Submit and wait | — | 0.837 | 0.725 | 0.769 | 0.772 |
| 1,097 | 2 | Map | 1.140 | 0.652 | 0.522 | 0.424 | 0.439 |
| 1,097 | 2 | Submit and wait | — | 0.616 | 0.333 | 0.369 | 0.399 |

At width two, all six pairs favored the cache in each continuous phase
with either extended list. First calls and single warm calls varied.
The first map includes pool creation at width two. With 1,097 options
it took longer in five of six pairs. Even the first two-input `lapply()`,
which skips the thread lookups, took longer in all six default pairs.
The middle half of the default warm two-worker map ratios spanned
0.946–1.651. Futures ran after maps, so the series does not measure
starting the pool with a future.

Each process ran [the full benchmark](../../../../map-benchmark.R)
with `identity` on two inputs and `future` on one. Width zero used
`lapply()` for both. Width one ran serial maps and real futures. Each case
included five calls after 100 ms idle, 21 warm calls and seven bursts
of 40 calls. Drop kept the last answer and keep saved all answers across
50,000 maps or 10,000 futures. The benchmark checked answers and the
caller's RNG state outside the timed loops.

## Reproduction

Use two [regular builds](../../../../../../doc/native-threads.md#build)
of `1370f9facd`. For the second checkout apply only the option change
integrated as `2f092a7fe4` before building.

```sh
git diff 2f092a7fe4^ 2f092a7fe4 | git -C "$second_checkout" apply -
```

We used GCC 13.3 with `-g -O2` and R's reference BLAS on Linux x86-64
(Core i7-8700K). We relinked the five affected C files against the same
remaining objects. The executable section of the unmodified relink
matched the control's byte for byte. The reviewed change on the same
base also matched the timed candidate.

```sh
study=tests/native-thread/evidence/runtime-redesign/dispatch/options
taskset -c 0-5 python3 "$study/compare.py" /tmp/option-run \
  --builds "$control_build" "$cached_build" > /tmp/option-pairs.csv
python3 "$study/compare.py" "$study" | cmp - "$study/paired.csv"
```

The first command uses Python 3.10 or newer and a fresh output directory.
It selects each `libR.so` under one launcher, limits OpenMP and OpenBLAS
to one thread and prepends [the option setup](options.R). Each round
runs widths 0, 1, 2, increasing list lengths and control then cached.
Even rounds reverse the entire order. The second command recomputes the
[pairs](paired.csv) from the [108 process records](rounds.csv) covering
7,668 samples. Wall microseconds are per-call medians. CPU milliseconds
cover each continuous loop across threads. Pairs include inclusive
quartiles, counts of lower and equal times and medians by build order.
[Other work](host.csv) averaged 0.392 of the six selected CPUs.

## Validation

[The regression](../../../../live-options.R) adds an explicit RNG policy
after a map, lets a future restore the previous setting and checks the
next map after collection. Removing only the cache clear in `SetOption`
made `identical(.Random.seed, seed)` fail with JIT levels 0 and 3.
Both builds passed with the
[stock-built fixtures](../../../../README.md#build-and-run).
The cached build also passed `live-pool`, `rng-streams`, `concurrent-native`,
`live-dll`, `map`, `lapply-compat`, `live-random`, `live-map` and `dots`.
