# When did the extra work appear?

We profiled the revisions immediately around the move to a single
evaluator. Each line combines [median elapsed milliseconds](history-times.csv)
and [millions of instructions](history-instructions.csv) for the same
warmed call. These are a separate timing series from the
[before and after comparison](README.md#elapsed-time). No workers ran.

| Build | Revision | Loop ms | Closures ms | Allocation ms | Loop M | Closures M | Allocation M |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| stock | `e85781e32c` | 308 | 264 | 203.5 | 3,678.2 | 2,985.2 | 2,209.4 |
| base | `5fa122ef74` | 291 | 266 | 210.5 | 3,632.4 | 3,166.7 | 2,321.9 |
| prior | `358e25d1fe` | 346 | 310 | 243.5 | 4,061.4 | 3,440.8 | 2,484.9 |
| unified | `ed1cec6db9` | 387.5 | 331.5 | 288 | 4,558.1 | 3,782.9 | 2,739.0 |
| preview | `c6c8fefdf3` | 416.5 | 353.5 | 280.5 | 4,764.6 | 3,903.3 | 2,815.5 |
| after | `8df4218898` | 326.5 | 306 | 226.5 | 4,115.2 | 3,584.2 | 2,576.1 |

The first step made the execution context and protection stack
depend on the caller. The arithmetic loop gained 429 million
instructions between `base` and `prior`. Of those, 366 million were
in the bytecode evaluator. The session had to select its own stack
throughout the loop even when it was the only interpreter running.

Using one evaluator and allocator added another 497 million
instructions on that loop. The dynamic thread-local resolver
accounted for 108 million of the increase. Another 96 million were
in `CONS_NR`, which allocates the argument cells for `%%`. Subsequent
changes through the preview added a further 206 million. See the
[exclusive counts by function](history-functions.csv). Inlining can
move instructions between functions, so compare totals as well.

## Method

We used the [same build flags and driver](README.md#repeat-the-measurements).
Two fresh processes per build ran seven calls each. The first pass
followed the table order and the second reversed it. All 420 results
across five workloads matched. Instruction profiles were collected
separately with Callgrind.

For the three consecutive revisions `base`, `prior` and `unified`,
we held the executable, BLAS and standard R libraries fixed at
`358e25d1fe` and selected only `libR.so` from the revision under test.
This isolates changes in the interpreter. The first unified revision
could build its shared library but could not load its own separately
linked graphics module until `13bd984d2d`. We checked the loaded
library path via `/proc/self/maps` for each configuration.

```sh
# Set prior and build to absolute paths to the two build directories.
export R_HOME="$prior" R_SHARE_DIR="$prior/share"
export R_INCLUDE_DIR="$prior/include" R_DOC_DIR="$prior/doc"
export LD_LIBRARY_PATH="$build/lib:$prior/lib"
taskset -c 0-5 "$prior/bin/exec/R" --vanilla --slave -f baseline.R
```
