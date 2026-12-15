# Shiny and Plumber spike

Apply these patches to the indicated package revisions. The adapters accept
a `background(expr, shared = FALSE)` return value in a Shiny `ExtendedTask`
or Plumber handler. They subscribe to the future with `later::later_fd()`
(later >= 1.4.0) and resolve or reject a promise on the main thread.
Each callback retains the future for the lifetime of the subscription.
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

The driver opens a real HTTP request that cannot complete until cancelled.
While that request remains outstanding, a Shiny task and a second request
must complete in the server process. A third request cancels the first, whose
error handler must send an HTTP 409. The driver closes stdin to stop the
loopback server. Each patch also includes tests for its package's public API.
