# Pending guide comparison

The [saved patch](guide-comparison.patch) contains the seven uncommitted guide files captured against `8044d9a774`. It adds an interactive table for maps, futures and shared writes, with separate choices for the runtime and timing phase. The guide currently uses its existing data.

An earlier table-presence regression failed against the old guide. A preview then used temporary historical measurements. Those data are not measurements of the final runtime and are excluded from this checkpoint. No browser check or timing run was performed while saving this patch.

- [ ] Record and independently check matched results for the chosen
  runtime revision and baseline `e898f6b99e`.
- [ ] Save genuine medians in
  `tests/native-thread/evidence/runtime-redesign/measurements/maps.csv`.
  The reader requires both builds, the warm, drop and keep phases,
  and widths zero, two and five. Width zero supplies the same build's
  serial comparison. Include the ten map workloads in the patch and
  the four future and shared-write workloads.
- [ ] Reconcile the patch with the current guide before applying it.
  Update the candidate revision in `benchmarks.qmd` and review the
  historical package labels in `limits.qmd`. The patch still labels
  the candidate `edd2341600`.
- [ ] Render the guide and run its browser checks with the genuine data
  at widths 320, 390, 900 and 1440. Check all twelve combinations of
  operation group, build and phase against the saved CSV, and verify
  the downloadable historical CSV.
- [ ] Repeat the guide check with the installed Ubuntu package and
  its versioned download links before publishing.

The existing [guide instructions](../../../../../doc/native-threads-guide/README.md) describe rendering, the browser dependencies and the packaged preview.
