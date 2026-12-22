# One worker pool and stock R 4.6.2

The preview used these measurements from 22 December 2026 UTC.
The [interactive guide](../../../../doc/native-threads-guide/README.md)
now uses the [allocator follow-up](../2026-12-22-0a1e91c538/README.md).
For the preview we compared two
minimal builds from source, stock `e85781e32c` and the fork at `c6c8fefdf3`.
Both used the same configuration, GCC 13.3.0 with `-g -O2` and the bundled
BLAS and LAPACK on Ubuntu 24.04.5 x86-64, Linux 6.8.0-155-generic. The
Intel Core i7-8700K has six physical cores. The OS scheduled each
process and its threads on CPUs 0 through 5, one per core.

The [homepage measurements](../examples/README.md) use the packaged
build, shorter loops and a separate timing script. They include
the simulation and bootstrap examples.

## Binary interfaces

The 42 installed headers were byte-identical. All 1,256 names and symbol
types exported by the minimal stock `libR` were present in the candidate
with [no new exports](symbols.json). The [debug information comparison](abidiff.txt)
reports four functions with changes in debug information and one variable
of a different size.

* `ALTREP(SEXP)` takes a pointer to an opaque object. In the internal
  object header the upper byte of `extra` now records worker ownership.
  The sizes of the header, `SEXPREC` and `VECTOR_SEXPREC` are unchanged
  at 8, 56 and 48 bytes, respectively.
* `DATAPTR(SEXP)` is now defined out of line. Its signature is unchanged.
* `R_FindSymbol` can fill in a private registration record.
  The internal `Rf_DotCallSymbol` now uses padding for `thread_modes`.
  The size of the record and the other offsets are unchanged.
* In the private context passed to `Rf_begincontext`, the bytecode
  stack entry now has the struct tag `R_bcstack`. The typedef remains
  `R_bcstack_t`. This lets the worker interpreter refer to it in a
  forward declaration. The sizes and member offsets are unchanged.
* `R_FunTab` grew from 30,760 to 31,480 bytes. Code that depends on
  offsets into the internal primitive table can break.

The function signatures are unchanged. The same tool reported no
differences in the bundled `libRblas` or `libRlapack`. The
[distribution study](../../compatibility/README.md) covers packages
using stock binaries and a build that enables additional features.

## Elapsed time in milliseconds

| Workload | Stock | Width 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Add an argument | 164 | 180 | 87 | 59 | 45 | 37 |
| Read a free variable | 613 | 589 | 226 | 154 | 118 | 96 |
| Allocate and index lists | 173 | 243 | 120 | 82 | 62 | 51 |
| 40 maps of 200 increments | 3 | 4 | 5 | 3 | 3 | 3 |

These are medians of five observations after warmup. Stock uses `lapply()`
and the candidate uses `mtlapply()`. At width one, the caller runs the
whole map. The first two workloads each use 60 byte-compiled loops
of 131,072 additions. Each call in the third makes and indexes 16,384
two-element lists. Timings use `proc.time()`, whose resolution here
is one millisecond. The last row is too short to infer small differences.

The [parallel data](parallel) contain 345 measurements, including the
same functions submitted as 60 separate futures. Per-job request times
can overlap. `requests` includes operations the worker performed on
its own. `session_requests` counts only requests to the caller. The
resident set and its high water mark cover the whole process.
All 75 measurements of the three loops submitted as futures recorded
zero session requests, including the loop with a free variable.

## Serial overhead in milliseconds

| Workload | Stock | Fork before starting workers | Four idle workers |
| --- | ---: | ---: | ---: |
| Arithmetic loop | 309 | 414.5 | 416.5 |
| Closures | 264 | 350 | 348 |
| Allocation | 200.5 | 281.5 | 280 |
| Vector arithmetic | 226 | 220.5 | 227 |
| Environment lookup | 222.5 | 193 | 193 |

The [serial data](serial) contain 14 observations per cell from two
sessions. The idle case starts four jobs and waits for them to finish
before timing. The fork took 34% longer on arithmetic, 33% longer on
closures and 40% longer on allocation than stock R, even before starting
a pool. Vector arithmetic and environment lookup took 2% and 13% less
time, respectively. Adding four idle workers changed the fork's medians
by −0.6% to +2.9%. Small differences can be noise.

The [serial profiles](serial-profile/README.md) trace the overhead to
interpreter state selection, allocation and ownership checks. They
include instruction counts for the same fork with threading compiled out.

## Reproduce

Configure and build in separate directories with `src` pointing to each
source tree. For the stock Git archive, copy the fork's `SVNINFO` file
into the source root to supply revision 90785 and the release date.
Set `stock` and `build` to the resulting build directories.

```sh
"$src/configure" --enable-R-shlib --with-x=no --without-recommended-packages \
    --with-readline=no --with-tcltk=no --without-aqua --disable-java
make -j8 R

# From tests/native-thread in the candidate tree
diff -qr "$stock/include" "$build/include"
python3 compare-symbols.py "$stock/lib/libR.so" "$build/lib/libR.so"
abidiff --fail-no-debug-info "$stock/lib/libR.so" "$build/lib/libR.so"

export TZ=UTC OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
taskset -c 0-5 python3 run-serial-comparison.py "$stock/bin/Rscript" "$build/bin/Rscript" \
    --idle-workers 4 --output serial
for log in serial/*.log; do sed '/^$/,$d' "$log" > "${log%.log}.csv"; done
taskset -c 0-5 python3 run-shared.py "$stock/bin/Rscript" "$build/bin/Rscript" parallel
```

`abidiff` 2.4.0 returned 4 for the differences in `libR` described above.
