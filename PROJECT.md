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
Give each invocation its own stacks, call frames and allocation pages.
Keep the closure, its enclosing environment and
the objects it reads in the same address space. Workers can evaluate
R code at the same time without a global interpreter lock.

```text
            Session                              Workers
   ┌────────────────────────┐           ┌─────────────────────────┐
   │ mtlapply / background  │── ready ─▶│ evaluate R or bytecode │
   │ then after its parent  │           │ private frames + pages  │
   │                        │◀─ result ─│ collect temporary data  │
   │ publish, notify, wait  │           └────────────┬────────────┘
   └───────────┬────────────┘                        │
               │ applies changes                     │ reads while R runs
               ▼                                     ▼
   ┌───────────────────────────────────────────────────────────────┐
   │ Shared objects, lexical environments, symbols, loaded packages │
   └───────────────────────────────────────────────────────────────┘
```

The session and workers run the same [evaluator](src/main/eval.c) and
use the same bytecode, including instruction addresses. A call from
a package binary enters the same C function as a call from R. Inside
the runtime, the [current interpreter](src/include/Rlive.h) selects
the call and protection stacks, error handlers, random stream and
[allocation pages](src/main/memory.c). The session still uses the
ordinary exported data symbols. Code that reads or writes those symbols
directly bypasses the thread-aware functions.

The Linux/glibc backend runs on the system pthread implementation.
Other builds keep ordinary serial R. Building a shared `libR` is
optional for standalone use. The installed headers are unchanged.

## Scheduling

The [R entry points](src/library/base/R/threads.R) share the
[pool](src/main/threads.c). Both the session and workers can submit
futures. The session publishes their results. A job can be
queued, running, awaiting publication or terminal. The pool mutex
protects transitions and queue membership. The scheduler releases it
before executing R.

### A map

1. The session resolves `FUN`, prepares `X` and preserves the map
   arguments. Empty maps and width one use the ordinary `lapply` loop.
2. For a parallel map, the session allocates the final list and queues
   one descriptor. A worker joins by claiming an input from the shared
   atomic index. The [worker loop](src/main/apply.c) claims one input each time it needs
   work. A short input never has to wait for the rest of a fixed group.
   A long input already in progress cannot be split.
3. Each runner writes directly into its claimed slot. The list has
   length zero during construction, with its allocated size recorded
   in `TRUELENGTH`. The worker keeps a private answer alive with one
   bit on its page or in its large vector header. During a session
   collection all writers stop and the collector also scans the
   list's shared answers.
4. Once the last runner exits the session restores the list's length
   and names. If the list has aged, it records the list once for the
   generational write barrier. A warning can end a runner early so an
   R handler can resume or unwind the map. A runner that acquired
   exclusive access yields at the end of its current input. The pool
   claims remaining indices from the same cursor. Leaving the map
   cancels only its own unfinished work. The map retains its list
   through the last cancellation even if its caller has unwound.

Each runner takes its cursor on entry to the outer loop. A nested
`mtlapply()` runs locally with its own index and random streams, even
if all slots are busy. The [nested map tests](tests/native-thread/nested-map.R)
cover native callbacks, errors and cancellation.

Arguments in `...` stay lazy. A worker that needs an unevaluated map
argument queues the original promise on the map and suspends. The
caller evaluates it outside the pool mutex. This leaves slots available
for work such as `wait(background(42L))` inside the argument. Later
reads use the promise's cached value. A returned closure can first
force an argument after the map has finished.

By default, the caller reserves six uniform draws for each
nonempty map, future or continuation. Each input receives its own
[random stream](doc/native-thread-rng.md), indexed by position. It
uses the same stream at width one or after a different worker claims
that index. Supplied arguments draw from the caller's stream.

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

### A worker submitting and waiting for a child

When a worker calls `background()` or `then()`, it reserves the child's
stream and hands the closure and arguments to the session. The session
adopts their reachable objects, including captured frames, before it
queues the call. A [child](tests/native-thread/nested-futures.R) can
then run alongside its caller or outlive it. A later assignment to a
captured binding is visible through the same environment.

When a worker reaches `wait()` or `wait_any()`, it checks for a
published result and subscribes to the requested futures under the
pool mutex. The first completion detaches all of the caller's
registrations and queues it on its original OS worker. The session
determines completion order when it publishes each result. The
scheduler never follows a chain of waits. A real cycle can remain
suspended until someone cancels a participant.

Each evaluation is a green thread pinned to its OS worker. A suspended
call releases its slot. The worker can resume a ready evaluation, run
a [requested future](tests/native-thread/nested-wait.R) or take more
work from the queue, including another input of the same map. Workers
with ready stacks take turns using the available slots. After a
[width reduction](tests/native-thread/live-pool.R) a worker can still
resume its own calls, even if it can no longer start new jobs.

A busy worker can yield at an R interrupt check or a map boundary.
Inside concurrent native code, an R callback can suspend on a future or
request a map argument. The same package routine may be entered again before
the first call returns. A worker holding exclusive access or calling
back on the session thread can only read completed results.

[Each evaluation](tests/native-thread/nested-stacks.R) has a guarded
C stack, bytecode stack and full `--max-ppsize` allowance. The worker
reuses one set of stacks between jobs. The
[full pool test](tests/native-thread/nested-pool.R) checks that the
collector traces both running and suspended calls. Cancelling a
waiter wakes it to unwind. Its independently held children continue.
[Worker handlers](tests/native-thread/nested-conditions.R)
can catch a child's original error. Only a session wait delivers the
child's queued warnings.

## Lookup design

The evaluator looks up a name when it executes the expression, including
in bytecode. Both interpreters start at the call frame and follow the
lexical chain. If the search reaches `.GlobalEnv`, they use the same
[cache of binding locations](doc/native-thread-effects.md#reading-a-shared-binding).
Either can fill an entry on a miss. Each read uses the current value
at that location. There is no need to predict the free variables.

* Workers read ordinary bindings directly while the session evaluates R.
  Maps and futures use the same [binding reader](src/include/Rlivecontext.h).
  The [search](src/main/envir.c) marks borrowed objects as shared for
  copy-on-modify. Rebinding a name changes the next lookup even if
  the previous object is still on the worker's stack.
* Before changing shared bindings or table links, the session closes
  reads and waits for readers to finish. It marks borrowed values as
  shared before a write or collection can remove their last binding.
  Readers resume after the update. Ordinary reads need no session work.
* Workers intern strings in the shared table, including new strings.
  Installing new symbols, loading a function from a package database,
  shared writes and some native operations require the session. Other
  workers can keep evaluating local code unless the operation needs a
  pause. Workers can inspect shared active binding metadata without
  triggering a getter. A read that needs the getter during concurrent
  evaluation raises an error. Forcing an ordinary shared user promise
  takes exclusive access and uses the promise's own environment.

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
   before enqueueing. Keep each lookup result in a request record or
   on the worker's stack across every checkpoint. Cancellation is
   a request, never proof that the last reader has stopped.
4. **Publish only finished graphs.** A worker stops mutating its result
   before the session adopts it. Other interpreters may then borrow it
   under the same rules as any session value.

The [internal object header](src/include/Defn.h) uses the high byte of
the immediate binding field to identify a worker page slot or a separate
vector allocation. Zero identifies a shared object directly. The low
byte retains the binding or promise tag. A bit per physical slot tracks
private access on each page. The allocating evaluation can reuse free
slots in any order, even beside objects held by other interpreters.

The [worker collector](src/main/memory.c) marks from the private stacks,
interpreter state, native preserves and active call. It stops at shared
objects. A private collection can run on one worker without pausing
the others. Every session collection, including a worker's explicit
`gc()`, parks workers and traces live roots across all allocation
areas. Suspended callers remain visible. The mark stack is sized when
the heap grows so the joint trace needs no allocation on a parked thread.

A worker can write any value it produces to an ordinary binding in a
shared environment. While that worker is parked the session takes
ownership of the reachable graph and applies the change. This clears
the slot tags individually. Other private objects on those pages stay
with the evaluation.

At completion the worker clears private access once per touched page
and once per large vector. It detaches each size class's allocated
prefix and immediately reuses the remaining slots. The session links
the prefixes into the young generation before reading the result or
collecting. The worker never traverses the answer. Each allocator has
a separate list in the young generation. Tracing removes live nodes,
so a partial collection can return the rest to an idle allocator by
relinking the list once. A full collection rebuilds free
lists around old results and keeps one warm area of up to 1 MiB of
small-object pages per idle worker. The [ownership tests](tests/native-thread/shared-pages.R)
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

The [native dispatcher](src/main/dotcode.c) resolves a name, address
or registered handle with the ordinary loader. An initialized DLL is
shared by all interpreters. Native code can write through a pointer,
retain objects and reach storage outside R's control.

| Operation in a worker | Where it runs |
| --- | --- |
| Reviewed routine or explicitly selected registration | On the calling worker using its private pages and protection stack |
| Unreviewed native call under the default policy | On the thread that started R, using the calling job's interpreter and private pages |
| Operation that needs exclusive access without thread affinity, such as parsing | On the calling worker using the session heap |

For an ordinary native call, the session parks the other workers and
borrows the calling job's interpreter. Workers resume when the call
returns. Preserved objects become shared at this boundary, including
objects held only in C storage.

On the first operation that requires the session heap, R parks peers
and [transfers](src/main/memory.c) all reachable private objects to
the session heap in place. A collection now visits both the suspended
session and the active job. An ordinary DLL call can also run on the
host thread with the worker's handlers and the host's C stack bounds.
An unwind stops at the [stack boundary](src/main/threads.c) and
continues on the originating thread. R never restarts the expression.
After that heap transfer, the end of this invocation releases the
other interpreters.

For unmodified binaries, callers can select [individual
registrations](doc/native-threads.md#existing-package-binaries). Package
authors can also supply a [registration table](doc/native-threads.md#package-author-opt-in).
R cannot make a DLL's static buffers or external libraries reentrant.
A package-created thread has no R interpreter.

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

The latest complete validation used `edd2341600`. Both regular builds,
the Ubuntu installer and the ASan, TSan and UBSan builds passed the same
137 native-thread checks. Upstream tests, strict-barrier checks, ABI
comparisons and the package replay also completed for that revision.

The stopped validation run at `6f25a797c5` completed five 137-check suites,
the rebuilt installer's 200-package replay, the upstream GC comparisons
and the five-build heap-limit and scheduling supplements. TSan's full
suite, strict barriers, the last installer package check and final
benchmarks remain incomplete. The
[saved checkpoint](tests/native-thread/evidence/runtime-redesign/pending/validation-6f25a797c5/README.md)
records the exact results and prepared workflows. The
[current checklist](TODO.md#runtime-redesign-checkpoint-27-december-2026)
tracks that work. The
[literal two-input study](tests/native-thread/evidence/runtime-redesign/dispatch/literal/README.md)
still shows a gap to `lapply()`. Speedup proportional to worker count
remains a goal.

See [checks and measurements](doc/native-thread-validation.md) and the
[200-package study](tests/native-thread/compatibility/README.md).
Ordinary use of an existing package, use while another job runs and use
inside the worker are different tests. For a performance report include
the number of physical cores, the thread count, input size, time for
`lapply()` and time for `mtlapply()` on the same inputs.
