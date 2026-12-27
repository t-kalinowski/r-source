# Shiny and Plumber with native R threads

The experimental patches below let a Shiny `ExtendedTask`, renderer,
Plumber handler or hook return a native R future. Use `background(f, x)`
to pass an input or request value. The caller evaluates `x` immediately.
The worker looks up free variables as it runs. Keep request, session
and reactive objects on the main thread.

Each adapter groups pending futures in a `thread_events()` set and
registers one `later::later_fd()` watcher per active loop. The set keeps
each future and its promise callbacks alive until completion. The main
thread resolves or rejects the promises. Use the [blocking-wait patch](later.patch)
for later 1.4.8.

## Keeping the loop responsive

A sleeping host must let workers run and serve requests when needed. The
[blocking loop test](direct-loop.R) arms a single watcher on both
`thread_event_fd()` and `thread_events()$fd`. The callback runs
`thread_poll()` before collecting completed futures. After draining
the set it submits a new batch with a different shared value, reusing
the same descriptor. Each of the three batches checks its answers and
watcher count. After collection no tasks may remain. The unmodified
later 1.4.8 loop timed out on this test. It pauses workers while
sleeping in native code. Apply [later.patch](later.patch) to the
1.4.8 source and install it in the same test library.

The patch uses an experimental C callable on the session thread.

```c
typedef int (*host_wait)(void (*block)(void *), void *);
host_wait idle = (host_wait) R_GetCCallable("base", "R_ThreadWait_v1");
```

Use it only for a blocking OS wait. No native frame may access R data
during the wait, including through pointers obtained before it.
The callback cannot call R, touch R data, jump out or throw across
the boundary. During the wait, workers can look up ordinary bindings
without waking the host. Keep watching the pool descriptor for writes,
lazy loading and publication. R restores the pause and marks borrowed
objects as shared before `idle` returns 1. A return
of 0 means the wait was refused, for example during an in-place
replacement. A host can nest the wait inside another native callback. Report that error to the caller. See the stock-built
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

To schedule another step without occupying a second worker while the first
runs, use `then()`. The first result becomes the next function's first
argument.

```r
item <- background(read_row, 17L)
scaled <- base::then(item, function(x) 4 * x)
answer <- base::then(scaled, function(x) x + 1)
wait(answer)
```

Shiny can use the same `rows` in a renderer or an `ExtendedTask`. An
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

The server holds one request open until cancellation. The driver sends
32 requests, then 12 bursts of 32 requests against the same 8 MiB vector.
Each burst starts with every worker busy. A control request verifies 102
pending jobs before it releases three workers. They run a Shiny task,
a renderer and 32 three-step chains. A preserialization hook reads the
same data. The driver checks process IDs, response identity, HTTP 422
errors and cancellation with HTTP 409. Closing stdin stops the server,
which checks that no tasks remain after collection and the dataset is
unchanged. The package tests also check that adding 23 queued calls
starts no additional watcher threads.

## Embedding hosts

Run `embed.py` with the path to a shared build's `Rscript` to check that
a running process can load `libR.so` with the default loader settings.
An oversized static thread-local storage block can prevent this even when
the R launchers work.

Add either or both host paths to exercise the public R API in RStudio and
Positron Ark. The test checks eager arguments, runtime lookups, continuations,
parallel maps and eight-worker startup. The Ark check requires Python's
`jupyter_client` and `pyzmq` packages.

```sh
env -u GLIBC_TUNABLES python3 tests/native-thread/integration/embed.py \
  /absolute/path/to/native/bin/Rscript \
  --rsession /absolute/path/to/rsession \
  --ark /absolute/path/to/ark
```

Either host option can be omitted. The driver asks the selected `Rscript`
for its R home and compares the resolved path with `R.home()` in each
host. It uses temporary XDG directories and sets R_HOME before the host starts.
It uses the caller's existing R package library. A host may report that it
has not yet tested the installed R version. The validation report records
the tested host versions.
