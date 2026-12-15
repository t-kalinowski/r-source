# Native threads in R

Design work on `native-threads-r-4.6.2`. The implementation under review is
`9fb85ed36c`, based on R 4.6.2 at `e85781e32c`. This file is the handoff for
the design. **Only edit this file during this phase.** The proposals below
are not claims about the current runtime.

## Start here

Use one R object space. Give each interpreter its own execution state and
allocation pages. A worker should run the actual closure against its actual
enclosing environment. It should be possible to read a million-element
ordinary vector without allocating a second vector header, transferring the
payload or walking the enclosing object graph.

The key distinction is **passing a value versus looking up a name**.

```r
x <- 1
add <- function(y) y + 1
read_x <- function() x
delayed <- function() { Sys.sleep(10); x }

a <- background(add, x)
b <- background(read_x)
c <- background(delayed)
x <- 2
wait(a)
wait(b)
wait(c)
```

* The caller evaluates the supplied argument to `add` before submission.
  The worker receives the value 1 and returns 2.
* The caller passes `read_x` as a closure. Its body reads `x` in the
  environment where the closure was defined. Either 1 or 2 can be correct,
  depending on when that read happens.
* If the assignment finishes before `delayed` reads `x`, it must return 2,
  even when the worker had already entered the function. The sleep illustrates
  timing. Tests need a deterministic ordering point.

Supplied arguments are eager at this boundary. Default expressions and
ordinary calls inside the worker still use R's lazy evaluation rules.
The application is responsible for ordering concurrent changes. There is
no promise of a consistent view across two lookups. A worker may keep using
a value it already obtained even if the caller removes its last binding and
calls `gc()`. The runtime owns that memory-safety obligation.

## Where to resume

The branch already has two paths. Read `src/main/live.c` and the
`R_live_*` sections of `src/main/{threads,envir,memory}.c` for the direct
path. Read `src/main/threadbridge.c` for the separate snapshot path.
Start with `tests/native-thread/live-lookup.R` for the public behavior.

The design review is in progress. Next, trace a lookup and a collection
through both the release source and the direct path. Identify which thread
can write each piece of state before selecting the synchronization scheme.
