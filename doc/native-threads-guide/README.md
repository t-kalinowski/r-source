# Native threads in R

The [overview](index.qmd) explains what the fork adds to R. Follow
[First steps](first-steps.qmd) to fit the four models in the illustration,
then compare [parallel maps](maps.qmd) and [background jobs](futures.qmd).
The [Development section](runtime.qmd) follows the same example into the
interpreter. The diagrams show possible execution orders. The
[benchmarks](benchmarks.qmd) compare stock R, the previous fork and the
shared heap on the same machine.

## Preview and render

Run from the repository root with Quarto, Python 3.9 or newer and
`Rscript` on the path. An ordinary R installation can build the site.

```sh
quarto preview doc/native-threads-guide
```

To build the static site, run `quarto render doc/native-threads-guide`.
Keep the entire `_site` directory together. You can open `_site/index.html`
offline for the examples and diagrams. Search needs an HTTP server.

Each page is a `.qmd` file. Edit the navigation in [`_quarto.yml`](_quarto.yml).
The [pre-render script](prepare.py) copies the four downloadable R scripts,
prepares the benchmark data and runs [`index.R`](../native-threads-site/index.R)
to fill the HTML templates in `doc/native-threads-site`. The
[Pandoc filter](fragments.lua) inserts the generated HTML at each
`data-fragment` block. Local previews show how to build the
fork. The [release build](../../tools/native-threads/README.md#local-preview)
renders the same pages with the packaged R and versioned downloads.

## Measurements

The pre-render script reads the [matched stock and candidate measurements](../../tests/native-thread/evidence/2026-12-23-af6c8ed70b/README.md).
Keep that directory when moving the project. To use a new run, change
`RUN` in `prepare.py` after recording the serial summary, raw CSVs and
package report. The package table uses the worker counts in `packages.json`.
Rendering checks the serial medians and computes the parallel medians,
ranges and speedups from the five timed samples at each width. The
examples use 30 measurements per cell from `stock.csv` and `examples.csv`.
The page table uses 20 warmed batches from `pages.csv` and the automatic
GC table uses 30 batches from `collections.csv` per width and workload.
The [active caller comparison](../../tests/native-thread/evidence/2026-12-23-f0731857c0/README.md)
uses 30 runs per cell in `readers.csv` and 12 runs with five continuous
readers in `writers.csv`. Set `CALLER_RUN` separately for this study.
The browser tests check all five widths against the raw data and verify
the downloaded timing CSV.

## Verify

The browser test needs the Node.js `playwright` package and Chromium.
Set `CHROME` to use an installed Chrome executable. The test opens
the local file at four widths, exercises the controls, checks the CSV
download and fails on script errors or network requests.

```sh
node doc/native-threads-guide/check.cjs
```

Set `R_THREADS_SITE` to test a directory other than `_site`.
Set `NATIVE_RSCRIPT` to the threaded Rscript executable to run the
First steps lesson and copied examples as well. They use only the threaded
build and its base packages.
The [implementation notes](../native-threads.md) describe the build and
the [integration guide](../../tests/native-thread/integration/README.md)
covers the experimental Shiny and Plumber adapters.
