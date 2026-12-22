# Checks for R 4.6.2 at `2005a248a3`

The Linux x86-64 development build passed all 125 checks in
[run.sh](../../run.sh). The extracted Ubuntu installer passed all 123
checks configured for that environment. These builds include the
attribute fix. The [first-borrow measurements](../2026-12-22-bb17e60372/README.md)
also cover the intermediate revision with the extra result scan.

## Sharing and lifetime

- [Worker roots](../../live-roots.R) checks a list of vectors, nested
  subscripts, native access, removal of the original binding, collection
  and cancellation. Reading one element shares that child and leaves the
  others eligible for in-place modification. A separate stress run
  repeated the five-worker case over 12 lists of 8,192 children each.
  All 98,304 children stayed shared after the owner acquired and dropped
  references, waited for the workers and forced collection.
- [Live lookup](../../live-lookup.R) checks that completing a warmed,
  read-only job adds no table updates. Shared binding changes and
  garbage collection still coordinate with readers.
- [Matrix operations](../../live-matrices.R) exposed an extra reference
  to the locked backing data of an ALTREP wrapper. The worker's table
  of views keeps those pointers alive without creating R aliases.
- [Native attribute changes](../../live-attributes.R) checks both
  automatic and concurrent native calls from an extension built by
  stock R. Reinstalling the same names or metadata pointer returns
  the stock result. Replacements, additions and removal still fail
  on the borrowed vector. Resetting its dimensions can strip dimnames
  and remains a write even if the dimensions pointer is unchanged.
- The concurrent replacement check passed 17,920 assignments with
  readers and collections at widths two, four and eight. The public
  [list result example](../2026-12-22-bb17e60372/handoff.R) still
  copied on modification. In the final build, Callgrind counted 132,957
  session instructions for 64 slots and 138,710 for 524,288 slots.

## Diagnostic builds

The upstream `make check-all` completed offline with all 29 packages
reporting `Status: OK`. The compiled and installed `libR.so` text
sections matched byte for byte before the run.

The 122 R scripts passed under ThreadSanitizer and again under
AddressSanitizer. The latter ran with leak detection disabled.
Memcheck reported zero errors in 11 scripts covering attributes,
environment attributes, roots, lookup, matrices, strings, groups,
generations, ownership, publication and bytecode replacement.
GCC at `-O0` and Clang 18 at `-O2` compiled the affected interpreter,
attribute, allocation, environment and thread sources.

The additional `--enable-strict-barrier` build passed 120 of 122 scripts.
Its two exceptions matched the [earlier build](../2026-12-22-0a1e91c538/README.md#validation)
with the original assertions. In [live-access.R](../../live-access.R),
checking the custom seed called the ALTREP length method once. The
regular build made zero calls. In [live-generations.R](../../live-generations.R),
three requests for a young collection caused three joint collections
in the debug build. The regular build made three young collections.

## Binary interface

The minimal builds with threading enabled and disabled each had all
42 installed headers byte-for-byte identical to stock R and all 1,256
dynamic exports with matching symbol types. The debug comparison to
the previous threaded build reports a change in the private header's
`named` member. The underlying C type changed from a 16-bit field in
an `unsigned int` to an addressable `unsigned short`. Compile-time
checks enforce the eight-byte header, the count's offset of four bytes,
its width and lock-free atomic access. The serial-only build's debug
report was unchanged after normalizing source line numbers.

The installer was built in the offline Ubuntu validation environment
with cached dependencies. The package is `r-4.6.2-threads`, version
`4.6.2-0.1.3-pre.2005a248a3`, architecture `amd64`. Its SHA-256 is
`953d05979b8cdebab9a4a289a8e984482f508c5e3199df10ca2ebce7c3a1c086`.

## Package behavior

The [final installer](packages.json) passed the standard comparison,
the warm-session run and the file monitor test on their first attempt.
The [earlier report](packages-first.json) retains the two failures
described below. Paths in the reports refer to the original test runs.

The original [compatibility study](../../compatibility/README.md) used
the same stock-built library for both interpreters. The 200 ranked
packages and 40 dependencies were read-only. We verified the 240
archive hashes, 29,498 installed files, three symlinks and 141 native
library hashes. All 2,949 routine registrations matched. The final
installer produced a byte-identical [package table](../../compatibility/results.csv)
and matched all 2,218 serialized answers. Each package contributed one
specific operation. A match covers the value and successful completion.
The study does not establish that every operation in a package is safe
to run concurrently.

| Worker calls | Matched | No pause | Resumed after a host call | Exclusive through completion |
| --- | ---: | ---: | ---: | ---: |
| One per package | 200/200 | 44 | 41 | 115 |
| Two together | 348/348 | 82 | 77 | 189 |
| Five together | 870/870 | 205 | 190 | 475 |

The other 800 comparisons covered four session scenarios. The
[26 exclusions](../../compatibility/repeat-exclusions.csv) applied only
when repeating the same operation concurrently. As in the earlier
study, the result comparison does not include warning streams.

### Two issues found during validation

1. **Reusing package state.** A separate test ran the operation in the
   session, reset the seed to 42 and called the same function via
   `wait(background(probe))`. At `0989f693af` 199 of 200 worker
   calls passed. The warm `tidyselect` 1.2.1 case also failed on
   earlier builds. Its native call through `rlang` 1.3.0 passed the
   existing names pointer back to `Rf_setAttrib` on the original list
   of 11 helpers. R now checks for a real write at the attribute cell.
   The focused case failed in three out of three sessions before the
   change and passed in three out of three afterwards. At `2005a248a3`
   all 200 warmups and all 200 worker calls matched stock, including
   `tidyselect`.
2. **Stopping the file monitor.** At `bb17e60372` all first-run
   answer files matched. The serial `watcher` process aborted after
   writing its answer, leaving 2,217 clean comparisons. A repeat
   completed all 2,218. In four blocks of separate launches, one of
   400 stock processes and two of 400 fork processes aborted after
   returning the same answer. In a further 20 sessions per runtime,
   `stop()` returned false and a monitor thread remained active in
   every case. The [updated probe](../../compatibility/probes.R)
   waits for a real file event and verifies shutdown. We kept this
   stronger test separate from the original workload for comparison.
   It passed in 120 fresh processes, 20 each on stock R and in the
   five single-call scenarios on this build.
