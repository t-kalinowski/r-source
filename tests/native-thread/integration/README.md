# Shiny and Plumber spike

Apply these patches to the indicated package revisions. The adapters accept
direct calls such as `background(f, x)` and detached expressions such as
`background(expr, shared = FALSE)` in a Shiny `ExtendedTask`, a renderer
such as `renderText()`, or a Plumber handler or hook.
Each adapter groups pending futures in a
`thread_events()` set and registers one `later::later_fd()` watcher per
active loop (later >= 1.4.0). The set retains each future and its promise
callbacks until completion. The main thread resolves or rejects the promises.
Direct work requires the [blocking-wait patch](later.patch) for later 1.4.8.
Only pass plain inputs to the computation. Access request, session and
reactive objects on the main thread.

## Direct calls in a blocking host

For direct work the session must also serve lexical lookups. The
[blocking loop test](direct-loop.R) arms a single watcher on both
`thread_event_fd()` and `thread_events()$fd`. The callback runs
`thread_poll()` before collecting completed futures. After draining
the set it submits a new batch with a different shared value, reusing
the same descriptor. Each of the three batches checks its answers and
watcher count. After collection no tasks may remain. The unmodified
later 1.4.8 loop timed out on this test. It parks direct readers while
sleeping in native code. Apply [later.patch](later.patch) to the
1.4.8 source and install it in the same test library.

The patch uses an experimental C callable on the session thread.

```c
typedef int (*host_wait)(void (*block)(void *), void *);
host_wait idle = (host_wait) R_GetCCallable("base", "R_ThreadWait_v1");
```

Use it only for a blocking OS wait, with no writable R pointers held.
The callback cannot call R, touch R data, jump out or throw across
the boundary. During the wait, workers can look up ordinary bindings
without waking the host. Keep watching the pool descriptor for writes,
lazy loading and publication. R restores the pause and marks borrowed
objects as shared before `idle` returns 1. A return
of 0 means the wait was refused, for example when another native frame
owns the pause. Report that error to the caller. See the stock-built
[host fixture](../fixtures/threadpolicy/src/policy.c).

## Reuse a dataset across requests

With the patched loop a handler can read the session's original vector.
Only the supplied index is evaluated in the handler.

```r
rows <- rep(c(1, 3, 5, 7), 262144L)
read_row <- function(i) rows[[i]]
api <- plumber::pr() |>
    plumber::pr_get("/row", function(i) background(read_row, as.integer(i)))
```

The detached path also supports reusing one dataset.
Submit a detached snapshot once at startup and retain the future. A request
can depend on that future without copying the dataset into its own snapshot.
The scheduler waits for all inputs before assigning the request to a worker.

```r
rows <- rep(c(1, 3, 5, 7), 262144L)
dataset <- background(rows, shared = FALSE)
api <- plumber::pr() |>
    plumber::pr_get("/row", function(i) {
        index <- as.integer(i)
        background(wait(dataset)[index], shared = FALSE)
    })
```

Shiny can use the same `dataset` in a renderer or an `ExtendedTask`. An
asynchronous renderer still holds up the invoking session's reactive flush.
Use an `ExtendedTask` to keep that session responsive during the calculation.

## Reproduce the integration test

From the R source root, with the package sources and dependencies available,
set `SHINY` and `PLUMBER` to clean checkouts of the indicated revisions,
`LATER` to the unpacked 1.4.8 sources,
`UPSTREAM` and `CANDIDATE` to the two R build directories, and `R_LIBS` to
a private installation directory.

```sh
# rstudio/shiny   44441410d0ba7898a7131e5b5d381773a53e09e6
# rstudio/plumber 393920505f289f914150d57e06d97347556a55dc
dir=$PWD/tests/native-thread/integration
git -C "$LATER" apply "$dir/later.patch"
git -C "$SHINY" apply "$dir/shiny.patch"
git -C "$PLUMBER" apply "$dir/plumber.patch"
"$UPSTREAM/bin/R" CMD INSTALL -l "$R_LIBS" "$LATER" "$SHINY" "$PLUMBER"
timeout 25 "$CANDIDATE/bin/Rscript" --vanilla "$dir/direct-loop.R"
timeout 45 python3 "$dir/loopback.py" "$CANDIDATE/bin/Rscript"
```

The server keeps an 8 MiB vector and creates a detached snapshot of it.
The driver keeps one HTTP request open until cancellation. It submits 32
direct jobs and direct response hooks reading the shared vector and
checks that none of those jobs took a snapshot. It then sends 12
bursts of 32 requests to the same server. Each burst starts with every
worker occupied. A control request verifies 102 pending jobs and exactly
8 MiB in detached buffers before it releases three workers. They run a
Shiny task, a renderer, and 32 pairs of background computations. Each
response depends on both results. A preserialization hook runs another
background calculation on the same data. The driver checks the process ID,
response identity, typed HTTP 422 errors and cancellation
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

Either host option can be omitted. The driver asks the selected `Rscript`
for its R home and compares the resolved path with `R.home()` in each
host. It uses temporary XDG directories and sets R_HOME and glibc loader
capacity before the host starts.
It uses the caller's existing R package library. A host may report that it
has not yet tested the installed R version. The validation report records
the tested host versions.
