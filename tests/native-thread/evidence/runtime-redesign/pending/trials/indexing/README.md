# Extracting a map input with `[[`

With two workers, the [trial](fast.patch) cut median paired wall time
by **8–10%** when each map returned 2,000 distinct nested lists. The
effect depended on the workload. With five workers, retaining the
answers from a loop of arithmetic maps took **4.7% longer**.

The control is `b6fd885b84`. The trial changes only `src/main/subset.c`.
It keeps the usual evaluation of the object, method dispatch and
evaluation of the remaining arguments with `evalListKeepMissing()`.
For an unclassed vector with one untagged positive integer scalar
index in ordinary storage, it skips allocating a pairlist cell for the
vector and interpreting the general indexing options. It uses the same
element extraction code as the default method. Both ordinary R calls
and map inputs can take this path. A custom ALTREP vector can observe
a change in how often R asks for its length.

## Paired wall times

The [initial measurements](baseline/summary.csv) compare stock R
4.6.2 (`e85781e32c`) with the control. Across four paired rounds,
two-worker maps of 200 increments took 1.36 times as long as the
control's serial `lapply()` on warm calls and 0.886 and 0.887 times
as long in the two continuous loops. At five workers the ratios were
1.48, 0.534 and 0.596. In this series `candidate` means the control.

The [public benchmark](ordinary/public.R) ran eight rounds in
[48 fresh processes](ordinary/processes.csv), one for each build and
width per round. Each build ran first in four rounds at each width.
The table gives the median of the eight [paired ratios](ordinary/paired.csv)
of trial (`fast`) to control wall time. **Below one favors the trial.**
Width zero uses `lapply()`. Widths two and five use `mtlapply()`.

Each cell shows **warm / drop / keep**. Warm is the median of 21
individual calls after warmup for `identity` and `increment`, seven
for the other cases. Drop and keep measure continuous loops with
automatic collection. Drop retains the last answer and keep retains
every answer.

| Map | Serial | Two workers | Five workers |
|---|---:|---:|---:|
| `identity` | 1.017 / 0.980 / 0.940 | 1.003 / 0.968 / 1.032 | 1.010 / 1.012 / 0.990 |
| `increment` | 0.911 / 0.890 / 0.930 | 1.016 / 0.969 / 0.963 | 0.981 / 0.966 / 1.005 |
| `named` | 0.897 / 0.911 / 0.947 | 0.948 / 0.929 / 0.979 | 0.987 / 0.894 / 0.947 |
| `distinct` | 0.934 / 0.928 / 0.937 | 0.905 / 0.914 / 0.919 | 0.995 / 0.934 / 0.956 |
| `balanced` | 0.990 / 1.017 / 0.997 | 1.000 / 1.002 / 0.982 | 1.016 / 1.022 / 1.047 |

The two list workloads use the same callback. The `named` input is a
named compact range of 200 integers. The `distinct` input is a named
vector of 2,000 ordinary integers. With two workers the trial won
seven of eight pairs for `distinct` in warm and drop, and all eight
in keep. Median CPU time per map in drop fell from 2,375 to 2,155 µs
and in keep from 2,220 to 2,040 µs.

Two slowdowns in keep appeared in both launch orders. For `identity`
on two inputs with two workers, six of eight pairs were slower. For
`balanced` on 40 inputs with 32,768 additions each and five workers,
seven of eight pairs were slower. Neither build recorded an automatic
collection or session request during those five-worker keep loops.
The [full summary](ordinary/summary.csv) covers all 480 pairs,
including additional phases for the small maps. It reports median
absolute deviations and separate medians by launch order.

## What the instruction counts include

Each [profile](profile.R) covers 20 maps of 200 increments, for
4,000 inputs. Total instructions fell **8.5% across both workers**
and 8.8% in serial `lapply()`. The
[markers](heap-callgrind.c) zero Callgrind's counters after warming
up, seeding and collecting. The interval includes the outer R loop
and the return from the first native marker through entry into the
last. It excludes final value and seed checks.

| Run | Total | `do_subset2` in C file | Inlined header | Inclusive `[[` |
|---|---:|---:|---:|---:|
| Stock serial | 19,329,969 | 5,688,000 | 0 | 5,688,000 |
| Control serial | 22,166,889 | 6,836,000 | 0 | 6,836,000 |
| Trial serial | 20,222,990 | 4,564,000 | 328,000 | 4,892,000 |
| Control workers | 25,933,356 | 7,602,771 | 0 | 7,602,771 |
| Trial workers | 23,724,707 | 5,025,727 | 380,000 | 5,405,727 |

The inclusive count for `[[` fell 28.9% on the two workers. In the
[thread records](profiles/threads.csv), serial is thread 1. For width
two sum threads 2 and 3. Thread 1 is then the coordinator. Work split
2,800 / 1,200 in the control and 3,198 / 802 in the trial. Callgrind
affects scheduling. The [combined counts](profiles/summary.csv) cover
all 4,000 inputs in both runs. Stock was measured twice with the same
counts. The [symbol list](symbols.csv) shows unchanged positions and
sizes for `bcEval_loop`, `Rf_eval`, `R_forceAndCall` and `do_lapply`.

The compact text files retain each raw thread total, incoming
`do_subset2` call record and selected annotated rows. For example,
the [first worker in the trial](profiles/fast-candidate2.cg-02.txt)
spent 4,335,148 instructions inside `[[`. Its library row accounts for
4,031,338 and the inlined header for 303,810. The source-only C row
repeats the inclusive count. Adding it again would double-count.
The [extractor](extract.py) matches the exact loaded library path
before abbreviating it and the source prefixes. Counts for callees
nest inside caller counts. The `CONS_NR` row includes other call sites.

## Observable behavior

The [indexing fixture](checks.R) compared interpreted and compiled
code, including missing indexes, active bindings, warnings, errors,
long vectors, lazy S3 methods, assignment during evaluation and
nested replacement. It also compared `mtlapply()` at widths one,
two and five with `lapply()` in each threaded build. The saved serial
results and map references matched [stock](checks/stock.csv) byte for
byte in [all six builds](checks/results.csv). Each build passed this
fixture and [26 more public checks](checks/passes.txt). ASan warned
about incomplete support for switching stacks with `swapcontext`.

A [separate example](length.R) uses the `threadpolicy` fixture's
ALTREP class. Its length method raises an error on the second query.
For `view[[3L]]` on a two-element vector, the [control](checks/length-control.txt)
made two queries and raised `second length callback`. The
[trial](checks/length-fast.txt) made one query and raised the ordinary
subscript-out-of-bounds error. The number of length queries is an
implementation detail. These callbacks can still change what the
caller observes. This case is separate from the RDS comparison.

## Reproduction

From this directory, verify the exported observations with Python 3.10+
without an R installation or the original build paths.

```sh
python3 -B verify.py
python3 -B ../operations/verify.py ordinary
```

For new measurements, use matched Linux builds with `--enable-R-shlib`
and reference BLAS. These runs used GCC 13.3, `-g -O2`, glibc 2.39 and
CPUs 0–5 on an Intel Core i7-8700K. Apply the patch to a separate
control checkout and keep the link position of `subset.o` unchanged.
Set `stock`, `control` and `fast` to the corresponding R homes and
`src` to the control source directory. Run from this directory.

```sh
set -eu
export LC_ALL=C.UTF-8 LANGUAGE=C OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
out=$(mktemp -d)
for name in stock control fast
do
    case "$name" in
        stock) home=$stock; mode=stock ;;
        control) home=$control; mode=candidate ;;
        fast) home=$fast; mode=candidate ;;
    esac
    export EXPECTED_LIBR="$home/lib/libR.so"
    "$home/bin/Rscript" --vanilla checks.R "$mode" "$out/$name.rds"
    cmp "$out/stock.rds" "$out/$name.rds"
done
cp -R "$src/tests/native-thread/fixtures/threadpolicy" "$out/"
mkdir "$out/library"
"$stock/bin/R" CMD INSTALL --preclean --no-byte-compile \
    --library="$out/library" "$out/threadpolicy"
for home in "$control" "$fast"
do
    R_LIBS="$out/library" "$home/bin/Rscript" --vanilla length.R
done
```

To repeat an ordinary timing, select `home` and `width` from the
process table. The final library confirmation line follows the CSV.
For a separate profile, select width zero for stock or width zero or
two for either threaded build. Compile the marker once with Valgrind
headers available. The recorded version was Callgrind 3.22.0.

```sh
export EXPECTED_LIBR="$home/lib/libR.so"
taskset -c 0-5 "$home/bin/Rscript" --vanilla ordinary/public.R \
    "$width" full identity increment named distinct balanced

cp heap-callgrind.c "$out/"
(cd "$out" && "$stock/bin/R" CMD SHLIB heap-callgrind.c)
export W="$out" R_HOME="$home" LD_LIBRARY_PATH="$home/lib"
export R_SHARE_DIR="$home/share" R_INCLUDE_DIR="$home/include" R_DOC_DIR="$home/doc"
run=$(mktemp -d)
taskset -c 0-5 valgrind --tool=callgrind --instr-atstart=no \
    --separate-threads=yes --callgrind-out-file="$run/profile.cg" \
    "$home/bin/exec/R" --vanilla --slave -f profile.R --args "$width"
for raw in "$run"/profile.cg-??
do
    callgrind_annotate --inclusive=yes --auto=no --show-percs=no \
        --threshold=100 "$raw" > "$raw.inclusive"
    python3 -B extract.py "$raw" "$EXPECTED_LIBR"
done
```
