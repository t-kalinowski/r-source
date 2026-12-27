# Guide patch ready for measured data

`guide-ready.patch` applies against `893041f8a9b7ad3e75f1a42c2ef80242cc068457`.
It remains unapplied to the source tree. No CSV fixture was created.

The original seven-file patch was captured against `8044d9a774`.
An isolated index read the current tree and applied that patch with
`--cached --3way --whitespace=error`. Git merged all seven files
cleanly, with no unresolved conflict entries.

## Overlaps and labels

- The later native-callback and reentry guidance in `limits.qmd`
  remains byte for byte. That file changes only the two historical
  package-study labels from the saved patch.
- The current caller-warning guidance in `maps.qmd`, the runtime
  manual's RNG and fork guidance, and `background.Rd` are unchanged.
  All other paths outside the original seven files retain their
  current blobs.
- The earlier-study reproduction line for `af6c8ed70b` was already
  present in the current benchmark page. The three-way merge retains
  it once.
- The candidate label changes from `edd2341600` to the frozen runtime
  `6f25a797c5`. The package-page cross-reference avoids retaining the
  older candidate label, while the table below it remains explicitly
  labelled `af6c8ed70b`.
- The guide README calls the input CSV's values recorded medians.
  The table divides those time medians. It does not display the
  independently computed median of paired ratios.

## Applicability checks

A second fresh isolated index started at `893041f8a9` and passed
`git apply --cached --check --whitespace=error`, actual cached
application, and `git diff --cached --check`. Its result matched the
first index's tree, `43988317ba1eb653ca42414a466273cf7c449abd`.
Python parsing and both changed JavaScript syntax checks passed.
No R, render, browser, build or timing process ran.

The patch changes seven guide files with 149 added and five removed
lines. The reader expects verified data at
`tests/native-thread/evidence/runtime-redesign/measurements/maps.csv`.
Use the real `$W/report-next/maps.csv` once the campaign reports and
audits complete. It requires candidate and baseline, warm/drop/keep
and widths zero, two and five for all ten maps and four operations.
Width zero supplies each build's serial reference.

The browser and installed-site checks remain pending. Apply the UI
only together with the verified real CSV, then check the controls,
CSV values and four viewport widths. The final-report drafts retain
their pending status until those checks and the full matrix finish.
