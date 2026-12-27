# Session notifications during shared writes

A worker sets one flag for queued work and clears another to wake the
session. In `spare` (`e63ea09471`) the flags are separate. In `flags`
(`1903b73df4`) they share a structure. Both builds use the same atomic
operations and reuse spare worker stacks.

With two workers, median time per scalar map fell from 5.79 to 5.18 ms
in the drop loop. Each write map sent 4,096 requests. Cells give the
median paired wall time ratio (`flags` / `spare`) for **drop / keep**
over six rounds. Drop saves the last result. Keep saves them all.

| Workload | Two workers | Five workers |
|---|---:|---:|
| Scalar writes | 0.892 / 0.911 | 0.958 / 1.004 |
| List writes | 0.945 / 0.958 | 0.986 / 1.011 |
| Two-input identity map | 1.025 / 0.959 | 1.032 / 1.006 |
| One future | 1.049 / 1.037 | 1.013 / 0.978 |
| Batch of 128 futures | 1.009 / 1.004 | 0.989 / 1.001 |

Identity took longer in five of six drop pairs at both widths.
Individual warm identity calls varied more (two-worker ratio 1.336,
MAD 0.348).

Another six rounds compared two builds with grouped flags against
`edd2341600` (`edd`). In `adjacent` (the `flags` build above), the two
stack pointers are together. In `apart`, the spare pointer follows the
map runner. Across both builds, drop and keep ratios for writes ranged
from 0.883 to 0.928 at two workers and 0.961 to 1.015 at five. The other
drop and keep ratios ranged from 0.955 to 1.053.

## Checking placement

The option cache in `2f092a7fe4` moved scheduler data forward 64 bytes
on this build. Two-worker scalar drop time rose 13.6% over `b6282b98c7`
in the median of ten pairs. Moving the old scheduler forward without
changing the source raised it 11.2%. Moving the new scheduler back
gave a ratio of 0.991 against the old build.

Over ten rounds, `flags` / `spare` scalar drop ratios were 0.904 at the
usual addresses and 0.979 after moving the scheduler back 64 bytes
(`B`). Draining a [queue of 1,000 parents](../heap-pages/parents/parents.R)
with one worker gave 0.981 and 0.999.

Moving only the two flags in `spare` gave drop ratios of 0.914 with
both on the earlier cache line, 0.907 with both on the later line and
0.906 after reversing their lines. Repeating the original layout gave
1.009. Sharing a line alone cannot explain the improvement.

## Reproduction

Use the [regular build](../../../../../doc/native-threads.md#build)
and the same launcher and packages for all libraries. We used Linux,
GCC 13.3, `-g -O2` and an Intel Core i7-8700K. Run each command with
`spare` then `flags` at width 2, then repeat at width 5. Use the
[benchmark](../../../map-benchmark.R) from `b38bfb9f81`. Set `build` to
the launcher build and `variant_dir` to the directory holding each
`libR.so`. We checked the loaded path after timing.

```sh
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
export R_LD_LIBRARY_PATH="$variant_dir:$build/lib:/usr/local/lib"
taskset -c 0-5 "$build/bin/Rscript" --vanilla tests/native-thread/map-benchmark.R \
    "$width" full identity
taskset -c 0-5 "$build/bin/Rscript" --vanilla tests/native-thread/map-benchmark.R \
    "$width" full future batch write_scalar write_list
```

Use fresh processes and reverse the entire order on even rounds. In
the three-build comparison (`stacks`), reverse only widths and workload
groups. Within each group use orders `012, 210, 021, 120, 102, 201`
with `edd`, `apart`, `adjacent` numbered from zero.

For each ten-round check run all five libraries on `parents.R queue 1000`,
then on `map-benchmark.R 2 full write_scalar` using the map script from
`edd2341600`. Start with positions 1, 2, 5, 3, 4 and advance each by one
modulo five every two rounds.

- `cache` used `empty` (`b6282b98c7`), `shift`, `bypass`, `options`
  (`2f092a7fe4`), `back`. For `shift`, relink `empty` after GNU
  `objcopy --set-section-alignment .bss=128` on `threads.o`. For
  `bypass`, use `options` with `RNG.o`, `dotcode.o` and `threads.o`
  from `empty`. For `back`, relink `options` after
  `objcopy --rename-section .bss=.lbss` on `sysutils.o`.
- `placement` used `spare`, `flags`, `flagsB`, `spareB`, `repeat`.
  For B use the same change as `back`.
- `cross` used `split` (`spare`), `early`, `reverse`, `late`, `repeat`.
  In GCC's assembly for `threads.c`, move `progress_wait` into the
  four-byte gap after `pause_reason` (`early`) or `requests_pending`
  into the gap after the original `progress_wait` (`late`).
  Move both for `reverse`. Reserve each vacated slot. Check unchanged
  object code and all other symbol addresses. Each repeat uses the
  first library's executable code.

The [summary](signals.csv) gives medians in µs per call or queue drain.
Each process contributes its median for each phase. Process CPU time can
round to zero. Ratios divide variant by reference within rounds. MAD is
their unscaled median absolute deviation. `faster` counts lower wall times.
The two `_first` columns split ratios by run order.
