# Shiny and Plumber spike

Apply these patches to the indicated package revisions. The adapters accept
a `background(expr, shared = FALSE)` return value in a Shiny `ExtendedTask`
or Plumber handler. Each adapter groups pending futures in a
`thread_events()` set and registers one `later::later_fd()` watcher per
active loop (later >= 1.4.0). The set retains each future and its promise
callbacks until completion. The main thread resolves or rejects the promises.
Only pass plain inputs to the computation. Access request, session and
reactive objects on the main thread.

From the R source root, with the package sources and dependencies available,
set `SHINY` and `PLUMBER` to clean checkouts of the indicated revisions,
`UPSTREAM` and `CANDIDATE` to the two R build directories, and `R_LIBS` to
a private installation directory.

```sh
# rstudio/shiny   44441410d0ba7898a7131e5b5d381773a53e09e6
# rstudio/plumber 393920505f289f914150d57e06d97347556a55dc
dir=$PWD/tests/native-thread/integration
git -C "$SHINY" apply "$dir/shiny.patch"
git -C "$PLUMBER" apply "$dir/plumber.patch"
"$UPSTREAM/bin/R" CMD INSTALL -l "$R_LIBS" "$SHINY" "$PLUMBER"
timeout 45 python3 "$dir/loopback.py" "$CANDIDATE/bin/Rscript"
```

The driver keeps one HTTP request open until cancellation. It sends 12
bursts of 32 requests to the same server. Each burst starts with every
worker occupied. A control request checks the pending count and releases
three workers to run a Shiny task and 32 independent pairs of background
computations. Each response depends on both results. The driver checks
the process ID, response identity, typed HTTP 422 errors and cancellation
with HTTP 409. Closing stdin stops the server, which checks that no tasks
or input leases remain after collection. Each fork also tests that adding
23 queued calls to an active loop starts no additional watcher threads.

## Embedding hosts

The installed R build can also be exercised through an existing RStudio
session process and a Positron Ark kernel. The test calls the public R API
from each host and checks shared input, snapshot input, continuations,
parallel maps, and eight-worker startup. The Ark check requires Python's
`jupyter_client` and `pyzmq` packages.

```sh
python3 tests/native-thread/integration/embed.py \
  /absolute/path/to/native/bin/Rscript \
  --rsession /absolute/path/to/rsession \
  --ark /absolute/path/to/ark
```

Either host option can be omitted. The script runs with temporary XDG
directories and sets R_HOME and glibc loader capacity before the host starts.
It uses the caller's existing R package library. A host may report that it
has not yet tested the installed R version. The validation report records
the tested host versions.
