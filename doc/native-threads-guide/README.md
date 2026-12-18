# Native threads in R

Open `_site/index.html` in a browser after rendering. The page contains
the diagrams, benchmark data and code examples. It works offline without
an R process or a web server. Move a rebinding across two direct calls
and compare explicit arguments with lexical lookup. Follow a vector
from submission to adoption, change which thread writes it, or compare a
continuation with a worker waiting for another job. Switch to isolated
snapshots to see how their dependencies differ. Diagrams show possible
execution orders. The
benchmarks compare stock R, serial R with and without a pool, direct
maps and individual futures on the same machine.

## Render

Run from the source root with Quarto and Python 3.9 or newer.

```sh
quarto render doc/native-threads-guide
```

The pre-render script reads the [matched stock and candidate measurements](../../tests/native-thread/evidence/2026-12-18-e4b7e5921b/README.md).
Keep that directory when moving the project. To use a new run, change
`RUN` in `prepare.py` after recording the serial summary and raw CSVs.
Rendering checks the serial medians and computes the parallel medians,
ranges and speedups from the five timed samples at each width. Update
the benchmark text and the browser's expected measurements together.

## Verify

The browser test needs the Node.js `playwright` package and Chromium.
Set `CHROME` to use an installed Chrome executable. The test opens
the local file at four widths, exercises the controls, checks the CSV
download and fails on script errors or network requests.

```sh
node doc/native-threads-guide/check.cjs
```

Set `NATIVE_RSCRIPT` to the threaded Rscript executable to run the copied
examples as well. The native-write example uses the [threadpolicy fixture](../../tests/native-thread/fixtures/threadpolicy).
Install that fixture with stock R into a private library on `R_LIBS`.
The other memory and scheduling examples only need the threaded build.
The [implementation notes](../native-threads.md) describe the build and
the [integration guide](../../tests/native-thread/integration/README.md)
covers the experimental Shiny and Plumber adapters.
