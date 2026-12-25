# Native threads in R

Open `_site/index.html` in a browser after rendering. The page contains
the diagrams, benchmark data and code examples. It works offline without
an R process or a web server. Move a rebinding across two calls
and compare explicit arguments with lexical lookup. Follow a vector
from submission to adoption, change which thread writes it, or compare a
continuation with a worker waiting for another job. Choose **Nested
future** to see how one worker can run its own child and how a second
worker can run it concurrently. Step through two
calls on one allocation page to see which slots the worker can reuse.
Diagrams show possible execution orders. The benchmarks compare stock
R, the previous fork and the shared heap on the same machine. The GC
table separates private, young and joint collections and shows the
fraction of elapsed time spent paused.

## Render

Run from the source root with Quarto and Python 3.9 or newer.

```sh
quarto render doc/native-threads-guide
```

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

Set `NATIVE_RSCRIPT` to the threaded Rscript executable to run the copied
examples as well. They use only the threaded build and its base packages.
The [implementation notes](../native-threads.md) describe the build and
the [integration guide](../../tests/native-thread/integration/README.md)
covers the experimental Shiny and Plumber adapters.
