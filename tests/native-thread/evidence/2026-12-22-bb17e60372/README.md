# What a worker does on first borrow

At `bb17e60372`, the worker sets the count of a borrowed R value to
65,535. In a one-worker probe over 65,536 fresh vectors, the first
pass made exactly 65,536 such stores. Repeating the probe twice over
the same vectors made zero more stores. The result was the same in
six fresh R sessions.

| Workers reading all 65,536 children | First pass | Second pass | Third pass |
| --- | ---: | ---: | ---: |
| 1 | 65,536 | 0 | 0 |
| 5 | 65,538–93,085 | 1 | 1 |

These are [ranges of store counts](repeats.csv) for the entire call,
including the map's own objects. The [probe](repeat-borrow.R) gives the
same list to each worker. The session checks every child with the
public C API before and after the workers read it. Several workers can
see a low count before any of them stores the maximum. All store the
same value. A worker that sees the maximum leaves the count alone.

## Why the owner's updates are atomic too

Suppose the owner loads 1 to increment it. A worker stores 65,535.
An ordinary store of 2 by the owner would lose the worker's update.
The owner now uses compare-and-swap. If it loses this race it observes
the maximum and stops. The same rule handles decrements.

The [instrumented runs](counts.csv) of the website examples and the
allocation loop recorded 171,280,067 attempted increments and decrements
and zero failed compare-and-swaps. In these warmed regions workers
stored the maximum on foreign values just 26 times. Most of the
updates were on local objects in the allocation loop. This measures
how often the race happened on these workloads. The [same-binary
experiment](../2026-12-22-atomic-refcount/README.md) measures the cost
of executing atomic instructions even when there is no contention.

The counts determine whether R can modify a value in place. They do
not manage object lifetimes or synchronize arbitrary writes to memory.
The collector still traces live references. Saturation lasts for the
life of an object, so a subsequent R assignment can incur an extra
copy even after the worker has finished.

## Returning a result

In the instrumented build we checked each counted reference from a
worker result back into the session. No unsaturated reference reached
the old publication pass in the demos or in the 125 native-thread
checks. Each counted reference is handled when stored. The worker
counts private references and saturates borrowed ones. Publishing
a private object to a still-running job also saturates it.

[The list example](handoff.R) returns one list containing many
references to a single shared value. Callgrind counted the warmed
`wait(background(...))` in each process. The session instruction
counts below include submission and collection. The checks for
identical results and copy-on-modify ran outside that region.

| Revision | Session, 64 slots | Session, 524,288 slots | Additional session instructions |
| --- | ---: | ---: | ---: |
| `bb17e60372` | 134,225 | 10,097,048 | 9,962,823 |
| `0989f693af` | 132,948 | 135,506 | 2,558 |

The worker executed 22,780 instructions on the small list and
54,017,943 on the large list in both builds. Removing the second
counting pass lets the session adopt the list without reading every
element. It still changes ownership for each distinct private object.

## Reproduce on Linux

Use the same six physical cores and [build settings](../2026-12-22-atomic-refcount/build.sh).
Run the following from the repository root with `STOCK` set to an
unmodified R 4.6.2 build. The extra counters are only for diagnostics.
The timed builds contain none of them.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 TZ=UTC
e=tests/native-thread/evidence
study=$e/2026-12-22-bb17e60372
out=$(mktemp -d)
mkdir "$out"/{src,build,lib,counters}
git archive bb17e603727d5f05ccd593bdd2f7c448affa8442 | tar -xf - -C "$out/src"
patch -F0 -p1 -d "$out/src" < "$study/counts.patch"
(cd "$out/build" && "$out/src/configure" --enable-R-shlib --with-x=no \
    --without-recommended-packages --with-readline=no --with-tcltk=no \
    --without-aqua --disable-java && make -j5 R)
cp "$e/2026-12-22-atomic-refcount/read-counts.c" "$out/"
(cd "$out" && "$STOCK/bin/R" CMD SHLIB read-counts.c)
cp -r tests/native-thread/fixtures/threadpolicy "$out/"
"$STOCK/bin/R" CMD INSTALL -l "$out/lib" "$out/threadpolicy"
R_LIBS="$out/lib" STUDY_COUNTS="$out/read-counts.so" \
    "$out/build/bin/Rscript" --vanilla "$study/counters.R" "$out/counters"
```

The [counter patch](counts.patch) records attempts, failed attempts
(`retry`), worker saturation stores on borrowed values (`shared`) and
unsaturated foreign references seen by the session at publication
(`unmarked`). Counts depend on scheduling and JIT compilation.

To repeat the instruction comparison, compile [region.c](../examples/region.c)
with `R CMD SHLIB` in a scratch directory with Valgrind headers available.
Copy `handoff.R` there. For each uninstrumented build set `R_HOME` to
the absolute build directory and run the commands there alongside
`region.so`.

```sh
export R_HOME LD_LIBRARY_PATH="$R_HOME/lib"
export R_DOC_DIR="$R_HOME/doc" R_SHARE_DIR="$R_HOME/share" R_INCLUDE_DIR="$R_HOME/include"
for n in 64 524288; do
    valgrind --tool=callgrind --fair-sched=yes --instr-atstart=no \
        --separate-threads=yes --callgrind-out-file="$n.cg" \
        "$R_HOME/bin/exec/R" --vanilla --slave -f handoff.R --args "$n"
    grep '^totals:' "$n".cg-*
done
```

Thread 1 is the session. Thread 2 is the worker.
