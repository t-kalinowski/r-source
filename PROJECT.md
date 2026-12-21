# Implementing native threads in R

This branch experiments with running R code on POSIX threads in one R
process. The base is R 4.6.2 at `e85781e32c`. `mtlapply()` maps over
independent inputs. `background()` returns a future that you can read
with `wait()` or pass to `then()`.

[Try the fork](https://t-kalinowski.github.io/r-source/) ·
[Build and API](doc/native-threads.md) ·
[Validation](doc/native-thread-validation.md) ·
[Tests](tests/native-thread/README.md)

## One process, one pool

R already knows how to keep two references to an ordinary vector and
copy it when one side modifies it. The worker can use the same rule.
Give each invocation its own call frames, protection stack and allocation
pages. Keep the closure, its enclosing environment and the objects it
reads in the same address space. Workers can then evaluate R code at
the same time without a global interpreter lock.

```text
            Session                              Workers
   ┌────────────────────────┐           ┌─────────────────────────┐
   │ mtlapply / background  │── ready ─▶│ evaluate R or bytecode │
   │ then after its parent  │           │ private frames + pages  │
   │                        │◀─ result ─│ collect temporary data  │
   │ publish, notify, wait  │           └────────────┬────────────┘
   └───────────┬────────────┘                        │
               │ applies changes                     │ reads during waits
               ▼                                     ▼
   ┌───────────────────────────────────────────────────────────────┐
   │ Shared objects, lexical environments, symbols, loaded packages │
   └───────────────────────────────────────────────────────────────┘
```

The [build](src/main/Makefile.in) compiles the evaluator and a subset
of the runtime twice. A partial link resolves calls among the worker
objects locally. The main evaluator and existing package binaries
continue to use R's ordinary globals. Worker code uses a
[thread-local interpreter](src/include/Rlive.h) and a
[per-invocation context](src/include/Rlivecontext.h). Both evaluators
live in the same executable or shared library. The C API entry points
that support workers dispatch using the current thread's interpreter.

The Linux/glibc backend runs on the system pthread implementation.
Other builds keep ordinary serial R. Building a shared `libR` is
optional for standalone use. The installed headers are unchanged.

## Scheduling

The [R entry points](src/library/base/R/threads.R) share the
[pool](src/main/threads.c). Only the session submits jobs. A job can be
queued, running, awaiting publication or terminal. The pool mutex
protects transitions and queue membership. The scheduler releases it
before executing R.

### A map

1. The session resolves `FUN`, prepares `X` and preserves the map
   arguments. Empty maps and width one use the ordinary `lapply` loop.
2. For a parallel map, the session wakes up to one runner per available
   slot. All runners use the same atomic next index. The
   [worker loop](src/main/apply.c) claims one input each time it needs
   work. A short input never has to wait for the rest of a fixed group.
   A long input already in progress cannot be split.
3. Each runner owns its answer list and a vector of input indices.
   The atomic index allocates work. No worker needs to read another
   worker's answer list. The initial list capacity is an allocation
   estimate and grows as needed.
4. The session adopts each part and fills the final list in input order.
   It restores names. A warning can return a partial list early so an
   R handler can resume or unwind the map. Leaving the map cancels
   only its own unfinished work.

The session evaluates arguments in `...` once, on first demand. A worker
can read an already forced argument during a wait. An unused argument
stays lazy. The worker resets its random stream between calls to `FUN`.
The [RNG proposal](doc/native-thread-rng.md) describes how reproducible
per-input streams could be allocated in a future version.

### A future

`background(f, x)` selects the function and evaluates supplied arguments
in the caller. The worker receives their values. Defaults and ordinary
calls inside the worker use R's lazy evaluation rules. In
`background(f(x))`, the worker evaluates the whole expression in a new
frame. A bare closure name invokes the closure without arguments.

A continuation holds one predecessor. It uses no worker until the
session publishes that predecessor's result. On failure or cancellation
the session propagates a dependency error. No user code runs in the
dependent job.

A worker can also use `wait()` inside an expression. A conditional branch
that never reaches a wait creates no dependency. A worker can wait on
a result being published or a job that started before it. Following a
chain of waits must lead back to a producer that can finish. Waiting
on a queued job could hold the very slot it needs. The
[wait tests](tests/native-thread/live-wait.R) cover these cases.

## Lookup design

The evaluator looks up a name when it executes the expression, including
in bytecode. Both interpreters start at the call frame and follow the
lexical chain. If the search reaches `.GlobalEnv`, they use the same
[cache of binding locations](doc/native-thread-effects.md#reading-a-shared-binding).
Either can fill an entry on a miss. Each read uses the current value
at that location. There is no need to predict the free variables.

* While the session is in a blocking wait, workers can read ordinary
  bindings directly. Maps and futures use the same [binding reader](src/include/Rlivecontext.h).
  The [search](src/main/envir.c) records borrowed objects as GC roots
  unless they are already permanent. The root set is keyed by object
  address. Rebinding a name changes the next lookup even if the
  previous object is still in that set.
* Before resuming R or native code, the session ends the read interval
  and waits for readers to reach a checkpoint. It marks borrowed values
  as shared before it can modify them. This prevents a writer from
  relinking a hash chain while another thread follows it.
* When the session is evaluating other code, a worker can queue a
  request. New symbols, lazy package loads, the first force of a map
  argument and shared writes can also require the session. Other
  workers can keep evaluating local code unless the operation needs a
  pause. Shared active bindings and unforced shared user promises are
  outside the supported subset.

`thread_info()$requests` includes direct reads. Only the subset in
`session_requests` had to go to the session. The [lookup tests](tests/native-thread/live-lookup.R)
use a gate to put a rebinding before, during or after computation
without depending on elapsed time.

## Ownership and collection

| From | To | Rule while a worker runs |
| --- | --- | --- |
| Session | Session | Normal R references. The session applies each shared assignment and removal, including those requested by a worker. |
| Worker | Same worker | Normal R references, mutation and copy-on-modify. |
| Worker | Session | Borrow an existing `SEXP`. The session keeps it reachable. |
| Session or another worker | Worker's private pages | Forbidden until ownership transfers. |

1. **An in-place writer needs exclusive access.** Each allocator owns
   disjoint nodes. Check the destination before writing, including
   through a cached binding location. Treat every foreign value as
   shared for copy-on-modify. Once the session decides to write in
   place, it cannot grant a new borrow until the write ends.
2. **Separate the name from the value.** Coordinate access to mutable
   binding cells with the environment owner. A reader receives the
   selected value. It never retains a writable shared cell or a pointer
   into a hash chain.
3. **Make live pointers visible to their collector.** Root the invocation
   before enqueueing. Transfer each lookup result from a protected
   session slot into the worker's roots without a gap. Cancellation is
   a request, never proof that the last reader has stopped.
4. **Publish only finished graphs.** A worker stops mutating its result
   before the session adopts it. Other interpreters may then borrow it
   under the same rules as any session value.

The [internal object header](src/include/Defn.h) uses the high byte of
the immediate binding field to distinguish private nodes from session
nodes. The low byte retains the binding or promise tag. The size of
the header and the locations of the other fields stay the same. Because
no private node is visible to another worker, a single ownership bit
of information is sufficient. The session clears the byte at publication.

The [worker collector](src/main/memory.c) marks from the private stacks,
interpreter state and active call. It stops at shared objects. A private
collection can run on one worker without pausing the others. A young
session collection can trace the job's shared roots while workers run.
A joint collection parks workers and follows edges out of the live
private heaps as well. The mark stack is sized when the heap grows so
the joint trace needs no allocation on a parked thread.

A worker can write any value it produces to an ordinary binding in a
shared environment. While that worker is parked the session takes
ownership of the reachable graph and applies the change. A page can
therefore contain published and private nodes. A final sweep releases
only wholly empty pages. A worker can retain up to 1 MiB of those empty
pages for later jobs, taking one page at a time as needed.

When a job finishes, the session adopts surviving pages and large
vectors without moving the objects. Returning a borrowed input needs
no new storage for its elements. A small result scattered across pages
can retain more storage than its payload. The [ownership tests](tests/native-thread/live-ownership.R)
exercise both early publication and reuse of storage.

### A counterexample to checking uniqueness only once

A replacement can call a warning handler after deciding to modify a
vector in place. If that handler handed the vector to a worker, the
worker could observe a change to an argument it already held. The
runtime defers new borrows and rejects submission or blocking waits
during the in-place part of a replacement.

```r
echo <- function(v) v
x <- c(1, 2, 3)
problem <- tryCatch(withCallingHandlers(
    x[1:3] <- c(7, 8),
    warning = function(w) {
        stopifnot(identical(x, c(1, 2, 3)))
        background(echo, x)
        invokeRestart("muffleWarning")
    }
), error = identity)
stopifnot(inherits(problem, "error"),
          grepl("in-place", conditionMessage(problem), fixed = TRUE))
```

The same issue arises with a coercion method in `names(x) <- labels`.
The [replacement tests](tests/native-thread/live-access.R) cover
ordinary returns, warnings and nonlocal exits.

## Native code and event loops

Native code can write through a pointer and bypass copy-on-modify.
The session pauses readers around unaudited native calls. Reviewed
routines can opt into concurrent execution in the initialized DLL.
The [registration contract](doc/native-threads.md#package-author-opt-in)
lists supported API calls. The [package examples](tests/native-thread/integration/packages/README.md)
exercise both a registration-only port and one that needed changes
to how the native code reads input.

When the caller blocks in `wait()`, `wait_any()` or `mtlapply()` inside
a native callback, the suspended caller cannot use its pointers.
Workers can run during the blocking interval. The session restores the
pause before running a handler or returning to the caller. The
[host wait API](tests/native-thread/integration/README.md#keeping-the-loop-responsive)
makes the same promise explicit for a host's own blocking system call.

A worker hands the result back before the job becomes terminal.
A host must service the pool descriptor as well as any individual
future or event set. The session may have to answer a request or take
ownership of a result before a completion can be signalled. Cancellation
also passes through publication. During shutdown the session cancels
queued work, wakes parked workers and joins the threads.

## Current validation

See [checks and measurements](doc/native-thread-validation.md) and the
[200-package study](tests/native-thread/compatibility/README.md).
Ordinary use of an existing package, use while another job runs and use
inside the worker are different tests. For a performance report include
the number of physical cores, the thread count, input size, time for
`lapply()` and time for `mtlapply()` on the same inputs.
