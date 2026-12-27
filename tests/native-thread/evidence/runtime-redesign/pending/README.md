# Pending runtime work

The [stopped validation checkpoint](validation-6f25a797c5/README.md)
records the latest completed checks, partial runs and prepared workflows.
Use it to identify the remaining work before following the earlier plan
below. Final benchmark timings have not started.

The implementation is committed on `feat/shared-heap-green-threads`.
The [dated checklist](../../../../../TODO.md#runtime-redesign-checkpoint-27-december-2026)
records completed work and the remaining verification. The latest complete
build, test and installer validation applies to `edd2341600`. Later
changes have focused checks and separate measurements.

The startup cleanup at `5cc107b261` passed its public descriptor
regression and 17 focused checks in each of the regular, ASan and TSan
builds. The regression first failed with two leaked pipe ends per
rejected attempt. It now also verifies a successful retry in the same
session. These checks used matched libraries with the combined source
through `4532e5779a` and the cleanup change.

## Work saved for continuation

- The [unmerged experiments](trials/README.md) retain patches, raw data,
  paired summaries and portable checks. The CPU-affinity mutex selector,
  grouped promise completion and interpreted scalar extraction are
  experiments. None is part of the current runtime.
- The [guide patch](guide-comparison.md) is saved with its original
  base revision. It still needs real measured data and browser checks.
  The generated preview fixture is outside Git.
- The [ownership probe](../ownership/README.md) is ready for the final
  matched-build comparison. It measures CPU inside the selected
  operations. The final measurements have not run.
- The [runtime](drafts/runtime-report.txt),
  [validation](drafts/validation-report.txt) and
  [measurement](drafts/measurements-report.txt) drafts preserve the
  unfinished report text. They contain placeholders and claims that
  need reconciliation with the exact measured and tested revisions.
- The [project documentation patch](drafts/project-docs.patch) records
  planned semantic updates. Its validation paragraph overlaps the
  current `PROJECT.md` and needs a three-way merge.
- The [combined extraction comparison](trials/repeat/README.md) has a
  build-composition script and plan. It has not been run.

## Remaining verification

1. Freeze the selected source revision and build with GCC 13, GCC 14,
   strict write barriers, ASan, TSan, UBSan and native threads disabled.
   Run the complete public suite, upstream checks, host integration and
   shutdown checks on that source.
2. Rebuild the Ubuntu package. Run the installed public suite,
   compatibility replay and upstream package checks. Record checksums
   for the new installer and source.
3. Measure the combined runtime against stock R, `e898f6b99e` and
   `a10bc7ef5e`. Keep individual, idle, burst and continuous timings,
   serial controls, CPU use, automatic GC and retained memory.
4. Replace report placeholders and the guide fixture with verified
   observations. Recheck the guide at the four supported screen widths
   and against the extracted installer.

The local working study is
`/tmp/r-runtime-20261227.Wec78avK`. It contains build trees, raw logs,
older measurements and continuation scripts. The checked-in source and
portable trial data preserve the changes independently of those
temporary build products.

The goal of beating `lapply()` for a two-input identity map remains
open. The completed literal-call study at `edd2341600` still misses it.
