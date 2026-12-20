# One worker pool and stock R 4.6.2

The [interactive guide](../../../../doc/native-threads-guide/README.md)
uses these measurements from 20 December 2026. The comparison uses two
minimal builds from source, stock `e85781e32c` and the fork at `5e28d7be65`.
Both used the same configuration, GCC 13.3.0 with `-g -O2` and the bundled
BLAS and LAPACK on Ubuntu 24.04.5 x86-64, Linux 6.8.0-155-generic. The
Intel Core i7-8700K has six physical cores.

The [homepage measurements](../examples/README.md) use the packaged
build, shorter loops and a separate timing script. They include
the simulation and bootstrap examples.

## Binary interfaces

The 42 installed headers were byte-identical. All 1,256 names and symbol
types exported by the minimal stock `libR` were present in the candidate
with [no new exports](symbols.json). The [debug information comparison](abidiff.txt)
reports two changes behind pointers and one variable of a different size.

* `ALTREP(SEXP)` takes a pointer to an opaque object. In the internal
  object header the upper byte of `extra` now records worker ownership.
  The sizes of the header, `SEXPREC` and `VECTOR_SEXPREC` are unchanged
  at 8, 56 and 48 bytes, respectively.
* `R_FindSymbol` can fill in a private registration record.
  The internal `Rf_DotCallSymbol` now uses padding for `thread_modes`.
  The size of the record and the other offsets are unchanged.
* `R_FunTab` grew from 30,760 to 31,480 bytes. Code that depends on
  offsets into the internal primitive table can break.

Neither public function signature changed. The same tool reported no
differences in the bundled `libRblas` or `libRlapack`. The
[distribution study](../../compatibility/README.md) covers packages
using stock binaries and a build that enables additional features.

## Elapsed time in milliseconds

| Workload | Stock | Width 1 | 2 | 3 | 4 | 5 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Add an argument | 164 | 162 | 81 | 56 | 41 | 34 |
| Read a free variable | 614 | 621 | 267 | 183 | 137 | 112 |
| Allocate and index lists | 175 | 200 | 174 | 119 | 91 | 75 |
| 40 maps of 200 increments | 3 | 3 | 4 | 3 | 3 | 3 |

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

## Serial overhead in milliseconds

| Workload | Stock | Fork before starting workers | Four idle workers |
| --- | ---: | ---: | ---: |
| Arithmetic loop | 310 | 323.5 | 324 |
| Closures | 265 | 272 | 272 |
| Allocation | 206 | 201 | 201.5 |
| Vector arithmetic | 226 | 219 | 220 |
| Environment lookup | 220 | 169 | 167 |

The [serial data](serial) contain 14 observations per cell from two
sessions. The idle case starts four jobs and waits for them to finish
before timing. The arithmetic loop took about 4% longer in the candidate
both with and without a pool. The effect of the fork depends on the code.

## Reproduce

Configure and build in separate directories with `src` pointing to each
source tree. Set `stock` and `build` to the resulting build directories.

```sh
"$src/configure" --enable-R-shlib --with-x=no --without-recommended-packages \
    --with-readline=no --with-tcltk=no --without-aqua --disable-java
make -j8 R

# From tests/native-thread in the candidate tree
diff -qr "$stock/include" "$build/include"
python3 compare-symbols.py "$stock/lib/libR.so" "$build/lib/libR.so"
abidiff --fail-no-debug-info "$stock/lib/libR.so" "$build/lib/libR.so"

export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
python3 run-serial-comparison.py "$stock/bin/Rscript" "$build/bin/Rscript" \
    --idle-workers 4 --output serial
python3 run-shared.py "$stock/bin/Rscript" "$build/bin/Rscript" parallel
```

`abidiff` 2.4.0 returned 4 for the differences in `libR` described above.
