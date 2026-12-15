# Native threads in R

Open `_site/index.html` in a browser after rendering. The page contains
the diagrams, benchmark data and code examples. It works offline without
an R process or a web server. Move a rebinding across two direct calls
and compare explicit arguments with lexical lookup. Switch to the
snapshot examples to follow a vector or a dependent job. Diagrams
show possible execution orders. The benchmarks show measured times,
sample ranges, CPU use, collection times and resident memory.

## Render

Run from the source root with Quarto and Python 3.9 or newer.

```sh
quarto render doc/native-threads-guide
```

The pre-render script reads the [matched stock and candidate measurements](../../tests/native-thread/evidence/2026-12-15-5b762a2d2c/README.md).
Keep that directory when moving the project. To use a new run, change
`RUN` in `prepare.py` after recording both summaries and the raw
`runtime-*.csv` files. Rendering checks the medians and speedups against
the five timed samples at each width.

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
