# Implementing native threads in R

This branch adds experimental support for running ordinary R code in
parallel on POSIX threads in one R process. `job <- background(f, x)`
returns a future. The caller can keep working while a worker evaluates
`f(x)`, then collect the result with `wait(job)`. For a parallel
`lapply`, `mtlapply()` splits the work across the pool and returns
results in input order.

**Implementation in progress** on `native-threads-r-4.6.2`, based on
R 4.6.2 at `e85781e32c`. The [review baseline](#what-exists-at-the-review-commit)
is `9fb85ed36c`. See [where to resume](#where-to-resume) for open
questions and [current validation](#current-validation) for results.

## Start here

Use one R object space. Give each interpreter its own execution state and
allocation pages. A worker should run the actual closure against its actual
enclosing environment. It should be possible to read a million-element
ordinary vector without allocating a second vector header, transferring the
payload or walking the enclosing object graph.

A worker looks up shared names as it evaluates them. It reads the
selected object directly, without a lock around evaluation. It collects
its own pages. The session takes ownership of objects the worker
publishes in a shared binding or returns as a result.

**Try it.** [Download a build](https://t-kalinowski.github.io/r-source/#install)
or [build from source](doc/native-threads.md#build)
and set `options(threads = 4L)`. Functions, expressions and parallel maps
use the session heap by default. A continuation inherits its parent's
evaluator. Use `shared = FALSE` for a detached expression. The
compatibility option `options(threads.direct = FALSE)` selects
snapshot evaluation for expressions and parallel maps. It leaves
explicit calls alone. Check `thread_info(job)[["direct"]]`.

| Priority | What drives it |
| --- | --- |
| [Preserve copy-on-modify](#a-counterexample-to-checking-uniqueness-only-once) | A caller's assignment must leave a vector already passed to a worker unchanged. Default element and attribute setters defer new readers. |
| [Shared lookup](#lookup-design) | Resolve every name at the point of use. Repeated reads of the same value share a GC root. |
| [Trace worker roots during shared GC](#collect-at-the-owner) | Old generations and native writers require joint tracing. Young collections can leave workers running. Workers collect private pages independently. |
| [Run worker bytecode](#bytecode-is-a-separate-execution-path) | Implemented for arithmetic and control flow. Six workers took 6.4–7.0 ms on a loop stock R completed serially in 32.8 ms. |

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
With explicit arguments, `background(sum, x)` and `then(f, sum)` also
accept builtins. The worker evaluates a call with pre-forced promises
through the normal primitive gate. It preserves argument names, quoted
data and result visibility. Special forms require unevaluated syntax
and stay outside this API.
The application is responsible for ordering concurrent changes. There is
no promise of a consistent view across two lookups. A worker may keep using
a value it already obtained even if the caller removes its last binding and
calls `gc()`. The runtime owns that memory-safety obligation.

## Proposed ownership model

Keep the direct path. One object space means an R pointer, a symbol, a
sentinel such as `R_NilValue` and an environment have the same identity in
every interpreter. Allocation and collection can still be private.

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

### Why a borrow works

In [Defn.h](src/include/Defn.h), a closure carries formals, a body and
an environment. For an ordinary lexical variable the symbol is a key.
The association with a value lives in a frame. Base bindings use the
symbol's value slot. Keeping a closure reachable keeps its environment
alive, including **current** bindings. Rebinding can remove the only edge
to a previously read object.

Suppose `held <- x` runs on the worker. The caller then does
`rm(x); gc(); x <- replacement`. The worker still needs the old value for
`held`. A subsequent lookup can obtain the replacement.

```text
worker frame                     session heap
  held ------------------------> original vector
  parent ---> enclosing frame -- x --> replacement vector
```

Both vectors survived this sequence on the measured build, including
collection after dropping the future and retaining the returned list.

The useful part of the weak-reference intuition is local to the worker
collector. It stops marking at an edge into the session. The session
collector must see a strong root for the duration of the borrow. R's
`NewWeakRef` in [memory.c](src/main/memory.c) accepts only certain key
types, and reachability through a weak reference alone cannot supply
this guarantee. No new R weak-reference object is needed.

One root suffices for the stable contents of an ordinary list. Crossing a
mutable edge inside it, such as reading `x$env$current`, needs a new
borrow of the selected value. Passing an environment preserves identity.
It never freezes its contents. An ordinary vector needs neither a local
header nor an ALTREP wrapper. A worker that writes a vector first makes
its own copy using R's regular replacement machinery.

## What exists at the review commit

| Call | Execution path |
| --- | --- |
| `background(f, x)`, `background(g)` for a bare name already bound to a closure | Direct invocation in the session object space. |
| `background(g())`, `background({ g })`, `then()`, parallel `mtlapply()` | Snapshot graph and an isolated copy of libR loaded with `dlmopen()`. |
| `mtlapply()` at width one | Ordinary serial `lapply` evaluator. |

This distinction matters for tests and benchmarks. Check
`thread_info(job)[["direct"]]`. The paths support different operations.
At the review commit the direct path rejected `shared = FALSE` and
submission inside a native callback. A direct result only needs conversion to a graph if a snapshot
consumer needs it. Prior snapshot benchmarks say little about direct calls.

Follow a direct call in the current implementation.

1. [`submit_call`](src/main/threads.c#L1668) preserves a call and result
   box. [`run_call`](src/main/live.c#L431) passes supplied values as
   already evaluated promises to `applyClosure`. This also handles a
   symbol passed as data.
2. Lookup starts in private R frames. At a shared frame,
   [`R_live_lookup`](src/main/live.c#L313) starts a fresh search through
   the actual environments. While the session waits, the worker can
   [read a binding](src/main/envir.c#L1179) and retain the value directly.
   The session handles lookups that need to allocate an R object or
   run R code.
3. [`R_live_collect`](src/main/memory.c#L1442) traces worker allocations
   only. The session [parks direct workers](src/main/threads.c#L849)
   around joint collections and unaudited native calls.
4. [`R_live_finish_heap`](src/main/memory.c#L1453) traces the result.
   [`reap_main`](src/main/threads.c#L614) calls
   [`R_live_adopt`](src/main/memory.c#L1569) to link surviving allocations
   into the session heap. A session result needs no worker pages.

### Cost of a free variable in a loop

I ran the following loop three ways on the review build.
The body was `s <- 0`, then `for (i in seq_len(n)) s <- s + weight`,
then `s`. Each call returned 10,240 for `n = 4096L` and `weight = 2.5`.

| Where the loop obtained its weight | Session lookups per call | One job | Four concurrent jobs |
| --- | ---: | ---: | ---: |
| Supplied argument | 5 | 1.20 ms | 2.70 ms |
| Local variable initialized once from the enclosing frame | 6 | 1.17 ms | 2.75 ms |
| Free variable in the loop | 4,101 | 30.83 ms | 76.12 ms |

Wall time covers submission through all waits. These are medians of five
warm batches on one i7-8700K with a four-thread pool. Each job does the full
loop. The existing `libR.so` SHA-256 starts with `e0d75a4e00479322`.
In that build each extra lookup added a session allocation and a
synchronization point. In a separate run, another 100,000 reads of the
same object retained 100,008 additional Ncells until cancellation.

## Lookup design

For `function(y) y + x`, the worker starts in a private call frame whose
parent is the closure's `CLOENV`. A supplied `y` is a forced promise.
The operator `+` has its own function lookup. The worker looks up `x`
only when the evaluator needs it. Each reference starts again in the
current frame. A frame-only lookup stops there. A value lookup follows
parents. A function lookup skips non-functions and respects missing
arguments.

Each job records the distinct objects it borrows in a C table cleared
on every session collection. It contains no mapping from names to
values. A worker may still hold an earlier value on its stack or
inside a local list after a symbol has been rebound. A young pass
promotes the entries. A joint trace keeps only reachable values.
`thread_info(job)[["peak_roots"]]` gives the high-water count.

[live-lookup.R](tests/native-thread/live-lookup.R) checks that each
extra read of a free variable performs one lookup. The peak root count
stays the same when the loop length doubles. It checks rebinding of
variables and functions across a wait, shadowing and retention over
removal and GC. Applications choose the order of concurrent updates.

**Shared assignments.** The worker evaluates the right-hand side and
parks for one assignment. The session locates the binding in the actual
environment chain, checks the locks and takes ownership of the reachable
private nodes in place. A shared environment or closure keeps its
identity. The worker may still hold references to the published nodes.
It treats them as shared from that point on, including any previously
private call frame. Only private binding locations may be reused by the
bytecode evaluator.

For a page with both owners, the private allocator records which slots
have moved. The session can trace and reclaim these nodes while the
worker continues to allocate from the remaining slots. The next session
collection traces the worker's references as well. This covers a second
assignment removing the first value while its producer still uses it.
See [live-bindings.R](tests/native-thread/live-bindings.R) and
[live-rebinding.R](tests/native-thread/live-rebinding.R).

**Apply loops.** The index `i` in `lapply` and `vapply` and the name
`dots` in `mapply` are fixed. At `d8baa3d40c` a worker asked the session
to install one symbol on each call. [live-map.R](tests/native-thread/live-map.R)
ran all three functions 24 times. The interpreted loop made 93 requests
including 21 lookups. Compiled, it made 92 including 20 lookups. With
the two names installed at startup, only those 21 and 20 lookups
remain. A two-worker map of 200 increments made eight requests each
for `.Internal`, `[[` and `i` before the change. Tracing `R_live_resolve`
afterward showed only the two function lookups per batch.

**Reading shared bindings.** During a blocking wait, each worker can
walk chains, follow parent environments and probe R's symbol and string
tables without taking a lock per lookup. Each use resolves the name
again. A worker records the objects it borrows as GC roots in its own
job. Symbols are permanent. Interned strings still need a root.

An unforced S3 registration can forward to `get(method, envir = home)`.
The worker can [follow that registration](src/main/envir.c#L1039)
on each use when the two arguments and the target are already available.
It leaves the registration alone. Replacing the target changes the
next lookup. [live-s3.R](tests/native-thread/live-s3.R) checks this
and runs the parallel bootstrap before a serial call can force the
registration of `mean.default`.

The session starts all batches of a direct map together. A worker
joins the read phase when it starts work or first needs a lookup.
Successful batches can finish without waking the session until the
last one. A warning, a failure or a request for session work wakes it
sooner. When the session resumes it closes admission and waits for
readers to reach a checkpoint, park or finish. It marks newly borrowed
values as shared before it can modify them. All of this uses the
existing scheduler lock at those transitions.

The boundary is a possible write. For example, `R_HashResize` relinks
the chains and `BINDING_VALUE` can expand an immediate scalar. A new
symbol or a lazy load still needs the session. A lookup can also queue
when the session is running other code. To measure this, take differences
of the `requests` and `session_requests` counters in `thread_info()`
around a map. The second counts the subset sent to the session.

In a 4,096-iteration interpreted loop, a single worker made 12,292
requests and used seven roots in both cases. Letting the worker read
while the session waited cut the session's voluntary context switches
from 12,292 to six and elapsed time from 122 ms to 3 ms (medians of
five warm runs on one Linux x86-64 host).

## What belongs to an interpreter

A subinterpreter is the state needed to enter `applyClosure`, allocate,
unwind and leave. Creating one should never require starting R, loading a
package, cloning an environment or constructing a second symbol table.

| Lifetime | Contents |
| --- | --- |
| Process | Code, immutable primitive metadata, sentinel identities and interned names. The session alone extends intern tables. |
| Session | Shared object pages, bindings, search path, namespaces, options, DLLs, connections, event handlers, finalizers and the roots of outstanding calls. |
| Pool thread | Native stack bounds and reusable storage for protection and bytecode stacks. |
| Invocation | Stack tops, `RCNTXT` chain, promise stack, conditions and restarts, visibility, current expression and source, interrupts, private heap, scratch allocations, caches and cancellation state. |

Bind a single thread-local pointer on entry. Start each job with a fresh
context. Return through one teardown path on success, R error or
cancellation. Retain only empty storage across calls. A nonlocal jump
must never cross threads. Run condition handlers and `on.exit` on the
worker. Deliver uncaught errors and unhandled warnings to the future.
Worker-local `tryCatch` and `withCallingHandlers` now receive structured
errors, including errors from primitives. Nonlocal returns run
`on.exit` and `finally` in the worker. [live-handlers.R](tests/native-thread/live-handlers.R)
checks cleanup order and an error raised by a handler. Uncaught errors
unwind to the invocation's top-level R context. A private shallow copy
gets the additional class `thread_error` before heap adoption. The
original message, call and extra fields survive repeated waits. A text
summary remains for dependent jobs. Runtime restrictions and cancellation
still escape to C.

**Warnings.** Ordinary warnings use the worker's calling and exiting
handlers. A private restart lets a calling handler muffle a warning.
The worker collects the rest in order and includes them in the result
graph, even on failure or when the value itself is borrowed. The session
removes them from the cached box before delivery on first wait.
[live-warnings.R](tests/native-thread/live-warnings.R) verifies reentrant
waits, suppression, the caller's warning policy and delivery across
worker and joint collections. Helgrind and Memcheck reported zero errors.
The [constructor tests](tests/native-thread/live-classes.R) exercise
`errorCondition`, `warningCondition`, `structure`, `match` and
attribute replacement. Both detectors pass. The worker can change
attributes on a private environment. Ordinary shared vectors undergo
copy-on-modify. Shared reference objects cannot be retagged.

[live-attributes.R](tests/native-thread/live-attributes.R) checks named
and partial attribute access, dimensions, dimension names, classes and
nested replacement in both kinds of R closure. Ordinary vectors use
their existing attributes. For a shared reference object the owner
answers exact queries and provides stable attribute cells for list
traversal. The test edits attributes during reads, then forces a joint
collection. Helgrind and Memcheck both passed.

[live-matrices.R](tests/native-thread/live-matrices.R) compares real,
integer, complex, missing and empty matrix products with serial R using
three `matprod` policies. Each job takes the caller's policy at
submission. The pool initializes the matrix data check before starting
threads. Column summaries run in the calling worker without nested
OpenMP. By-row construction and array filling use read-only access to
inputs, including compact ranges. Returning a 4 MiB named input beside
its eight-column cross product and means adopted 41,520 bytes on this
build. Both detectors passed. The linked BLAS must itself allow
concurrent calls.
Diagonal construction uses read-only input pointers for all five
atomic types. Both detectors passed the expanded matrix test with
diagonal, NaN and infinite-value checks.

[live-math.R](tests/native-thread/live-math.R) exercises cumulative
functions, complex numbers, rounding and special functions. The
exported stack checks now use the worker stack bounds. Otherwise
Mathlib's `choose` compared a pthread address with the session stack
and tried to signal a spurious stack overflow through the session.
Keep both inputs and the result protected in `complex` when a
read-only data pointer can allocate. The new test passed with
private GC torture, Memcheck and Helgrind.

**S3 dispatch.** `UseMethod` searches private caller frames, registered
methods and the remaining search path in R's usual order. Direct map
batches have the same lexical parent as `lapply` (the base namespace).
The worker uses the session's preserved implicit classes. It creates
the suffix of `.Class` on its own heap. The session follows mutable
parent links and retrieves individual attributes of shared reference
objects on request. Base and package registrations mark their original
S3 forwarding promises when creating them. The session reads the method
name and its home from the registration frame. It follows the target
with ordinary binding checks, including when a package uses an alias.
Replacing either binding with a user promise or active binding fails
before evaluating it. The S3 and lazy loading tests passed both detectors.
[live-s3.R](tests/native-thread/live-s3.R) covers method precedence,
implicit classes, cold base methods, delayed replacements and changing
parents. `NextMethod` uses the worker's arguments and contexts. It can
pass changed formals and named additions down a chain and end at a
primitive. `InitNames` populates every primitive slot at startup. Reuse
those permanent objects for `.Primitive` and method dispatch, keeping the
same gate on calls. `unclass` and factor conversion operate on private
results. Helgrind and Memcheck reported zero errors. Nondefault
`R_USEMETHOD_FORWARD_LOCALS` and S4 dispatch remain outside this path.

**Typed conditions.** `stop` and `warning` now pass the original
condition to their internal default handlers after signalling it.
Workers preserve its fields across unwind and publication. An
unhandled worker error must be a list with a scalar message first.
Worker restart targets must be private environments. The expanded
constructor test covers signalling, local handlers, named restarts
and repeated waits on a borrowed condition. Both detectors pass.
The existing `conditions.R` and `warnings.R` pass in both modes.

**TLS budget.** The eighth isolated evaluator failed to load after the
new symbol caches raised static TLS per libR to 248 bytes. Grammar and
namespace symbols are immutable. Initializing them once during session
startup reduced the TLS segment to 144 bytes. Both launchers now run
eight isolated workers with the same loader settings. The class test
also checks quoted syntax. Keep immutable tables out of worker TLS.

The expression, node and protection stack overflow conditions are the
immutable objects preserved by the session at startup. Worker copies of
these C statics were never initialized. The handler test now catches
an expression overflow on the caller and reuses the worker. Both
Helgrind and Memcheck reported zero errors.

Helgrind found 64 conflicts in that test. Two workers could match the
same unevaluated `on.exit` call by writing temporary marks into the
argument cells. [match.c](src/main/match.c) now keeps a byte per
supplied argument in the invocation, like the existing formal marks.
Empty-vector allocation also saved and restored shared GC torture
counters on workers. Each invocation now owns them. Helgrind and Memcheck
now report zero errors. Use the existing worker message buffer for
formatting conditions. An 8 KiB TLS array exhausted static TLS space
when loading the snapshot evaluator in the same process.

**Call frames.** [live-calls.R](tests/native-thread/live-calls.R)
checks `parent.frame()`, `withVisible()`, vector assembly with `c()`
and the identities of the empty, base and global environments.
The caller of a nested function is another worker frame. Returning
a session environment confers no write access. Dynamic calls through
`do.call` use the same primitive gate. `call` builds a private argument
list, preserving names and quoted expressions. `::` selects an export
and `:::` reads the namespace frame of an already loaded package.
Workers cannot load a new
namespace or force an arbitrary shared promise. Both S3 lookup
through a local session frame and `stats::median` exposed an
uninitialized second copy of the namespace marker. Use the existing
session symbol. `seq_along` borrows the permanent length primitive.
Both detectors pass on the expanded call and S3 tests.

[live-environments.R](tests/native-thread/live-environments.R)
exercises computed names with `get`, `get0`, `mget` and `exists`.
Default existence checks ask the owner only about presence, so a
promise or active binding stays untouched. Inherited mode searches
and `as.environment` follow shared parent links through the owner.
`assign`, `list2env`, `rm`, delayed assignment, active bindings and
locks all use the same ownership check before changing a frame. Readers
can inspect lock and active flags through the owner without invoking a
binding. The test also returns a locked environment with an active
counter and a delayed value, then uses both after collection in the
session. Helgrind and Memcheck passed.

**Mapping environments.** An `eapply()` callback that replaced one
binding could relabel the results. Read the names and values before
calling the function. Direct workers now support `eapply()` and
`as.list()` on environments. Only the owner traverses shared frames.
It filters hidden names before reading bindings. The tests check
private edits, shared references, both frame layouts, empty frames,
and rejection of active bindings and unforced user promises.
[live-generations.R](tests/native-thread/live-generations.R) parks
the first callback, removes both original bindings and runs a young
and a joint collection. The worker still returns both names and values.

At `3f274c96e9` each name needed a request to install the symbol and
another to read its binding. The session now resolves the selected
names together. It keeps the same promise and active binding rules
as a single lookup, marks each value shared and lends the list as one
root. The worker copies only the list of pointers. On a 512-binding
frame, requests fell from 1,035 to 12 for `as.list()` and from 1,032
to 9 for `eapply()`. Peak roots fell from 523 to 12 on each. The
test compares the counts for 256 and 512 bindings.

**Selecting names.** At `7f7dfc070f`, `background(mget, keys, env)`
needed 8,194 requests and 4,100 roots for 4,096 ordinary keys. The
session can now resolve them in one group. The job needed three
requests and five roots. A worker can edit a private key vector, so
its address cannot serve as a cache key. The session stops before a
missing-value callback. The worker evaluates the callback before
reading any later binding, including an active binding or promise.
Inherited searches and mode filters retain individual lookups.
[live-generations.R](tests/native-thread/live-generations.R) drops
the original bindings while the worker waits. Both values survived
a young and a joint collection.

At `7581b85d28` a missing first key with `ifnotfound = list(NULL)`
still needed 8,192 requests and 4,099 roots. The session now checks
which defaults require evaluation and keeps grouping past ordinary
defaults. The worker supplies the defaults at the original positions.
The same call used two requests and four roots.

At `de2a92d93f`, a callback that returned normally ended grouping for
the rest of the call. With `identity` as the default for a missing name
on either side of 4,096 keys, the interpreted wrapper in
[live-environments.R](tests/native-thread/live-environments.R) made
8,217 requests and the compiled wrapper made 8,218. Both peaked at
4,119 roots. The worker now resumes at the next key. The session fills
only the unread slots of one list while the worker is parked. The
worker builds the R result separately, so callback values stay private.
The two wrappers made 24 and 25 requests and peaked at 23 roots each
at 256, 512 and 4,096 keys. A callback that waited through a rebinding
and collection saw the original value before the wait and the new
value on the next read of the same name.

**Listing names.** Direct workers can now use `ls()` and `objects()`.
The session returns the selected names without reading any values.
Sorting uses a private copy. The first unsorted result keeps the
frame's order, including when the worker lists the same frame again.
[live-references.R](tests/native-thread/live-references.R) also lists
an active binding while the session adds 250 keys and changes the
environment's class. The active binding remains untouched.

**Recursive maps.** [live-map.R](tests/native-thread/live-map.R)
first failed at `rapply()`. Enabling the usual evaluator still left
one request to install `X` for each matching element. With this symbol
installed at startup, the extra requests fell from 2, 16 and 64 to
zero at all three sizes. `eapply()` uses the same symbol. The test
checks all three return modes, edits to a borrowed vector and closures
that keep individual leaves across worker and session collections.

When a session callback submitted jobs at the leaves of a computed
list, collecting at the first leaf ran the finalizer of the second.
An ALTREP list need not retain the branch it returns. `rapply()` now
uses the same traversal at every depth and protects each branch
until the recursive call returns. The environment reached the second
job and was released after dropping both handles. The test covers
an outer and a nested computed list.

Replacement mode used to compute each branch twice, once for the
shallow copy and again to visit its leaves. It now traverses the copy.
The same finalizer test counts one visit in both list and replacement
mode at each depth.

**Typed maps.** A direct `vapply()` tried to write to compact ranges
returned by its callback. A snapshot job that filled two columns from
the same 10,000 doubles copied 80,000 extra bytes. Read scalars with
the element accessors. For longer results, `vapply()` and snapshot
capture now share [the copy loop](src/main/duplicate.c). It copies
contiguous data directly and reads computed regions into the final
storage. Both local and borrowed ranges now work. The snapshot job
copied zero extra input bytes. A raw vector with only an element
reader also passed in the session.

[live-options.R](tests/native-thread/live-options.R) caught a separate
in-place writer. Passing `.Options` to a queued call exposed later edits
to its cells. While direct jobs exist, option updates now copy the
pairlist spine and retain the values. `getOption` consults the owner
on each call. A one-million-element option returns with zero
adopted bytes. Partial-match warning switches, like the expression
limit, are evaluator settings captured at submission. Direct workers
pass evaluated `options()` arguments to the session. The ordinary
handler validates the request and returns previous values with their
visibility. Local warning handlers run first. The session's `warn`
setting determines whether to discard, defer or convert an unhandled
warning to an error. Overlapping `table()` calls used to restore each
other's temporary `warn = 2`. A handler now converts warnings just
during factor conversion, leaving the session option alone.

[live-frames.R](tests/native-thread/live-frames.R) checks the worker's
own `sys.*` stack, `match.call`, `rm` with dots and named `vapply`
results. A compiled nested call lost its source reference. Saved
instruction offsets subtracted the session's code address from a
pointer into the worker's translation. Both the running and saved
locations now use the executing stream. The complete call matches
serial R with source retention on. `as.vector` leaves interned symbols
intact and uses the ordinary list behavior. Both detectors passed.

[live-eval.R](tests/native-thread/live-eval.R) checks `eval`, `evalq`,
`eval.parent`, `expression` and `substitute` on worker frames and shared
environments. To substitute a shared promise the session returns its
original expression, even when the value is already known. This lookup
bypasses neither the active binding restriction
nor the write checks when the result is evaluated. Both detectors passed.

[live-matching.R](tests/native-thread/live-matching.R) exercises
`match.arg`, `switch`, `stopifnot`, `anyNA`, `identical` and returning or
editing a closure's formals and body. Distinct shared external pointers
are compared on the owner. No address crosses the boundary. Workers
reject comparisons involving a private and a shared address, or
distinct shared promise objects. A duplicate default in `switch` reports
the error without deparsing the two branches. Both detectors passed.

`isNamespaceLoaded` and `loadedNamespaces` see the session registry.
[live-packages.R](tests/native-thread/live-packages.R) compares direct
calls and maps with exports from xfun, assertthat, magrittr
and RColorBrewer. The namespace behind the returned function has the
same identity as in the session. No isolated interpreter starts. Both
detectors pass with the worker running before the serial reference.

**Lazy bindings.** At startup the session marks original base promises
and the S3 table's forwarding promises separately. At package load it
marks the bindings installed by the namespace loader. The session can
then fetch the export and its private helpers on first lookup. Follow a
base S3 forwarding entry to the base binding and check that target too.
Calling its original `get` unconditionally ran a delayed replacement on
the caller. Marks belong to the promise, disappear on force and never
cross serialization. [live-lazy.R](tests/native-thread/live-lazy.R)
checks concurrent first use and delayed replacements in both kinds of
namespace. This assumes the session trusts its installed package databases
and loader code.
In direct mode all six function cases in `thread-core.R` now pass.
Its subsequent assertion about a snapshot of a rebound variable
intentionally belongs to the snapshot evaluator.

Keep the two builds of the same evaluator sources for now.
[Makefile.in](src/main/Makefile.in) binds worker calls locally on Linux.
[Rlive.h](src/include/Rlive.h) and
[Rlivecontext.h](src/include/Rlivecontext.h) redirect state in that build.
This keeps the serial evaluator and existing exported data symbols usable
by old packages. It does **not** make a C static private to each worker.
Audit writable statics and unresolved references in `evaluator.o` from
each admitted primitive. For example, primitive argument lists outlive a
worker heap. [InitPrimitiveFormals](src/main/names.c) now preserves one
immutable set at session startup. This removes a request type and cuts
static TLS per libR from 152 to 112 bytes on this build. The first
named `log` call in [live-calls.R](tests/native-thread/live-calls.R)
now makes the same two lexical lookups as a warm call, down from four
requests on a fresh worker.

The pool also builds a dispatch table indexed by primitive offset once
before starting threads. `attr<-` and `@<-` share a C entry but have
different permissions. The same holds for `class` and `.cache_class`.
Unlisted offsets report the actual operation name even through an
alias. A compiled loop of 250,000 `oldClass(x)` calls on one worker
fell from 36 to 20 ms median in seven runs here. The previous worker
searched the full permission list on every call.

**Messages.** Ordinary `stop("item ", 3L, " failed")` now runs the base
R message builder, including dots, `lapply`, character coercion, `unlist`
and `paste`. The worker reads the session's initialized type table. String
scratch buffers are thread-local and integer and logical formatting bypass
the session caches. Workers leave the message untranslated when no domain
is supplied.

**Formatting.** The expression `quote(a + b) == "a + b"` used to enter
the session deparser, corrupting its protection stack even when the
answer was right. Link the worker's own deparser and numeric formatter.
The job owns its print parameters, decimal separator, browse limit and
encoder buffers. Trace the strings in those parameters. Ask the session
about base operators used to parenthesize calls and the language
comparison setting. Formatting a name must not force its binding.
S4 and external pointer deparsing remain outside the worker contract.
[live-format.R](tests/native-thread/live-format.R) compares expressions,
closures, numeric and complex vectors under two decimal settings
while the session also formats and collects. Helgrind went from 2,408
reports in 296 contexts to zero. Memcheck also reported zero.

[live-sprintf.R](tests/native-thread/live-sprintf.R) reproduced a
reentrancy problem in stock R too. A nested `sprintf` called from
`as.double` overwrote the outer prefix. Keep a small buffer on each
call's stack and grow it via `R_alloc` for long strings. This removes
the need to save the prefix around `as.character` and handles unwind
on either path. Numeric inputs use element reads. In a separate
comparison against stock, 40,003 ordinary formatted strings serialized
identically. The new test passed Helgrind and Memcheck.

`format`, `format.info` and `nchar` now use read-only inputs and
private work buffers. The session chooses the Unicode width table
when setting the locale, so a first width lookup has no cache to
initialize. The binding, paste and character buffers live for one
invocation and are freed on any exit. This also reduced the ELF TLS
segment to 80 bytes on the test build. The expanded formatting test
passed both detectors, including Unicode widths, compact inputs and
two concurrent decimal marks.

[live-character.R](tests/native-thread/live-character.R) extends this to
substrings, replacement, case conversion, trimming, repetition and
`chartr`. Read only the requested indices of compact arguments. After
225 caught translation errors, Memcheck reported 14,392 bytes directly
and 16,200 indirectly lost. Translation specifications now use one
`R_alloc` block each, with cursors on the stack. The error loop passes
with zero definite leaks and Helgrind reports no errors. In the session,
800 seeded cases in UTF-8 and C locales matched stock byte for byte.

[live-regex.R](tests/native-thread/live-regex.R) covers fixed strings,
TRE and PCRE2, captures, bytes and nested handlers. Direct matches use
the PCRE2 interpreter to avoid the session JIT stack. The session
resolves byte-marking flags before launching workers. A real concurrent
run aborted in glibc although Helgrind passed. Two more iconv handles
for wide characters now live and close with the job.

Worker checked C allocations and compiled patterns register a destructor
and their current R context. Normal release removes the entry. A jump
releases resources in the abandoned contexts before leaving the C stack.
Cancellation drops the whole list. A nested handler can therefore catch
a pattern error and resume an outer match. Cancelling it in a suspended
warning handler exposed a further 8 KiB translation buffer leak. Release
the buffer before signalling. The expanded test passed 80 consecutive
runs, Helgrind and Memcheck with full definite leak checking.

Formatting now includes `formatC`, `encodeString`, encoding changes
and path components. The worker uses local string operations and asks
the session to expand a leading tilde because Unix R uses process
state and a static buffer. The expanded [formatting test](tests/native-thread/live-format.R)
passed both detectors. The existing [text workload](tests/native-thread/text.R)
also passes directly, including named quantiles and `tools::file_ext`.
Compiling `platform.c` for path expansion gave the worker a second
address for `do_syssleep`. The [lookup test](tests/native-thread/live-lookup.R)
caught the broken pointer comparison. Pair the session entry with
the cancellable worker sleep in the normal primitive dispatch table.

[live-formula.R](tests/native-thread/live-formula.R) checks that a
returned formula keeps its local frame and sees later changes in its
enclosing environment. A borrowed formula keeps the original environment.
Namespace tests, `apply`, `mapply`, `Map` and `forceAndCall` run through
the worker evaluator, including S3 length dispatch without a shared
writable primitive cache. Both detectors passed.

The stats DLL now computes `terms()` on the direct path. The formula
operators are session symbols installed at DLL initialization. One C
stack frame owns each expansion's variables, frame names, protection
index, bit width and flags, including recursive expansion. The C entry
points for scratch storage, translation, symbol creation, deparsing,
attributes and duplicate detection use the caller's interpreter.
[live-terms.R](tests/native-thread/live-terms.R) passed Helgrind and
Memcheck, including 70 columns and private GC torture. A separate
comparison of 303 formulas in both term orders produced identical
serialized results on stock R, the serial branch and four workers.

The registered `.External2` model frame routine evaluates row selection
and `na.action` through the worker's `Rf_eval`. Reference queries report
borrowed objects as shared. Attribute transfer after row selection
uses the private allocator. [live-model-frame.R](tests/native-thread/live-model-frame.R)
checks a locally captured `<<-` in the callback, column metadata,
private GC torture and errors. It passed both detectors. The full table
workload, including `xtabs()`, passes directly too.

Model matrices borrow numeric columns, factor codes and contrasts
through read-only pointers. The factor pattern matrix stays private
for no-intercept models. [live-model-matrix.R](tests/native-thread/live-model-matrix.R)
covers shared frames and terms, contrast evaluation, interactions and
matrix-valued predictors. Both detectors passed. Cold `summary.lm`
dispatch now works, including the final column binding step.

`cbind` and `rbind` protect coerced arguments while reading them.
The recycling loops take read-only inputs. Both detectors passed
the expanded matrix test with data-frame dispatch, deferred labels,
list columns, recycling and private GC torture. The entire LAPACK
workload, including the subsetted model summaries, passes directly.

[models.R](tests/native-thread/models.R) runs weighted `lm` with
missing rows, factors, summaries and predictions on both paths. A
gate orders a transformation change before a direct fit. After GC
the returned model still sees a second change through the original
formula environment. Snapshot predictions keep the old transform.
The direct run passed Helgrind and Memcheck. Coefficients, residuals,
summaries, predictions and design matrices from 60 weighted fits were
`identical()` to stock R.

An explicit `environment<-` call in the session retargeted a formula
already passed to a job. The replacement now copies a borrowed formula
on either side and brackets reentrant calls like other attribute setters.
Check the destination at the worker's `setAttrib` entry too. The formula
test covers the original counterexample, moving both compiled and
interpreted closures, and keeping the new environment across full GC.
It passed Helgrind and Memcheck.

[live-messages.R](tests/native-thread/live-messages.R) also caught
an indirect call into the session allocator. `inherits()` used the parser's
`mkFalse` to allocate a logical scalar. Helgrind showed conflicts on
the session generation lists and allocation counters. The worker now
uses the existing logical constants. The same run went from 42 reports
in 28 contexts to zero. Memcheck also reported zero errors.

### Bytecode is a separate execution path

On a threaded-code build, `R_bcEncode` embeds addresses of labels in
the session's `bcEval_loop`. The worker's loop has different addresses.
[`live_code`](src/main/eval.c#L7283) reads the session's initialized opcode
table and substitutes worker addresses in a private copy of the instruction
stream. It preserves operands, offsets and the shared constant pool. This
needs no session request. The session initializes the worker opcode
table before starting any pool threads. This removes a `pthread_once`
check from translation and makes the initialization order explicit to
Helgrind.
The invocation roots each translation alongside its source body.

The worker checks the whole stream before executing its first instruction.
Arithmetic, short-circuit logic, type tests, `switch`, binding reads, ordinary assignments,
indexing, closure construction, variadic calls and primitive calls through
`PRIMFUN` are eligible. Other bodies use their R expression on the worker.
There is no retry after an error. The bytecode binding cache can hold
only private cells. Misses use the ordinary lexical resolver. The
interrupt counter belongs to the invocation. Each nested body enters
the same check, including a compiled promise. Compiled `.Call` uses
the same registration check as expression evaluation. Inline frames
still use the expression path.

[live-bytecode.R](tests/native-thread/live-bytecode.R) verifies actual
entries via `thread_info(job)[["bytecode"]]`, checks local collections
under vector arithmetic, tests shared writes and cancels a compiled loop.
It also runs 12,000 nested compiled calls, forwards named arguments
and verifies that a forbidden call in an unused argument is never
forced. One `[[` previously took an allocation loop out of bytecode.
The test now covers vectors, matrices, arrays, environments, dots as
indices and S3 indexing. Only the session can examine mutable attributes
on a shared reference. Both Helgrind and Memcheck reported zero errors.
The branch test also checks the compiled entry count for short-circuit
evaluation including `NA` and unreachable errors. Switch offsets come
from the read-only constant table.

Compiled replacement calls refer to shared language constants.
Neither evaluator sets the optional assignment bit on those constants
while a direct reader can be present. Keep pending-assignment flags
on private binding cells. A setter such as `length<-` can choose how
much of a shared input it needs. [live-bytecode-replacement.R](tests/native-thread/live-bytecode-replacement.R)
checks actual execution, nested updates, unchanged inputs, concurrent
use of the same compiled body, shared updates and shortening a
million-element range. For `x[i] <<- value`, search from the enclosing
frame. Flag only a private binding cell. Previously the bytecode could
flag an unrelated local `x`. For a shared target the worker reads the
value and sends the completed replacement to the session without ever
acquiring a writable shared location. The compiled test covers both
destinations with a local variable of the same name.

**Fixed-work comparison.** [direct-benchmark.R](tests/native-thread/direct-benchmark.R)
runs twelve calls of 131,072 additions with an explicit weight. It uses
the same `compiler::cmpfun` body on both builds with JIT off, includes
submission and waits, and checks each answer and worker entry outside
the timed interval.

| Fixed total work | Elapsed ms |
| --- | ---: |
| Stock R 4.6.2, serial bytecode | 32.8 |
| Branch, serial bytecode | 32.8–33.2 |
| Direct, one worker | 30.6–30.8 |
| Direct, two workers | 16.0 |
| Direct, four workers | 8.4 |
| Direct, six workers | 6.4–7.0 |

These are ranges of two process medians on the i7-8700K. Each process
measures seven samples after warmup, averaging five batches per sample.
Run stock, serial and ascending widths, then reverse the order. The
review build took 77 ms on six workers because it evaluated the stored
expression. This single loop cannot establish general serial overhead
or scaling for allocation-heavy tasks.

## When the session can lend a value

R's copy-on-modify rule is useful for **payloads**. For example, if the
caller runs `x[1] <- 7` after passing `x`, it must replace its binding
with a modified copy. `MARK_NOT_MUTABLE` on the session side and the
worker's foreign `REFCNT` rule implement the two directions. A worker
that assigns `local <- x` still has to copy before modifying `local`.
Superassignment may update an enclosing private frame. Stop at a shared
target, including the implicit global target if no binding exists.

For complex assignment, keep a borrowed value in the temporary
bindings until the setter runs. The worker always sees a saturated
reference count on it. A setter that writes must copy. A setter can
also replace the entire value without touching it. [live-ownership.R](tests/native-thread/live-ownership.R)
checks both cases on a nested list. [live-sequences.R](tests/native-thread/live-sequences.R)
checks shortening a compact million-element double sequence to two
values under GC torture. With only the setter changed, the evaluator
still copied the full input. Deferring the copy reduced peak job heap
from 8,016,616 to 16,568 bytes. Both detectors passed the sequence test.

### A counterexample to checking uniqueness only once

At the review baseline a warning handler saw `1 2 3`, yet a call it
queued with that argument later returned **`7 8 7`**. One occupied worker
kept the call queued until the replacement finished. Stock R also changed
an alias saved with `held <<- x` in that handler. The current build rejects
the submission even before a pool exists.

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

[`VectorAssign`](src/main/subassign.c) warns after the uniqueness check.
The session now records the outermost `R_live_writer` context around
default `[<-`, `[[<-` and `$<-` value replacement. It defers lookup
requests and rejects shared submissions and blocking waits. Existing
readers continue. A normal return or a jump past the owning context
clears the marker. Assigning to an environment still allows an active
binding to run R code. See [live-access.R](tests/native-thread/live-access.R).

The same interval exists in attribute setters. A custom
`as.character()` method invoked by `names(x) <- labels` submitted
the original unnamed vector, yet a queued reader got the new names.
Warnings during `dim(x) <- value` and `attr(x, "dim") <- value` also
exposed an in-place target. The default element and attribute setters
now share `R_begin_replacement` and `R_end_replacement` in
[Defn.h](src/include/Defn.h). The checks run after method dispatch.
The three new regressions passed Helgrind and Memcheck. A separate
probe dropped a parent list during a job, collected the session and
changed the remaining alias. The worker still saw its old child value
in both the expression and bytecode evaluators.

Compiled `[[<-` can also inspect an ALTREP right-hand side for cycles
after selecting a writable list. Its callback may re-enter R and submit
a job before the store. The public regression in `live-access.R` first
observed a queued job receiving the modified list. Guard the bytecode
vector, matrix and array paths during this interval. Reject a new shared
submission while the store is pending. The regression and both
detectors pass with this guard.

**Loop variables.** In [live-access.R](tests/native-thread/live-access.R)
an ALTREP method queues `background(echo, item)` while a `for` loop
fetches its second string. Both evaluators used to return `"second"`
to the worker. Read each element before deciding whether to reuse the
previous scalar or its binding. Protect a string across allocation of
the new scalar. The loop now ends with `item` equal to `"second"` and
the worker returns `"first"`. A raw vector with only an element reader
also works now that both evaluators use `RAW_ELT`.

**Apply indices.** A `[[` method passed its first subscript to a
queued worker. The worker received 1 from `lapply()`, but 3 from
`vapply()` and `mapply()` after three iterations. `vapply()` now checks
for sharing before writing the next index. `mapply()` keeps each index
in the argument expression alone. It can then detect when a method
shares the scalar or a callback retains the expression through
`substitute()` or `sys.call()`. In either case, build a new subscript
expression for the next call. The interpreted and compiled methods
passed 24 runs of [live-access.R](tests/native-thread/live-access.R).
[live-map.R](tests/native-thread/live-map.R) repeats the capture in
a worker collecting on every allocation. Memcheck and Helgrind
reported zero errors for both tests.

An `eapply()` callback can also read the subscript of its argument
with `substitute()` and `parent.frame()`. In both evaluators it
returned `3, 3, 3` and a queued worker saw 3 for the first index.
Allocate a new scalar when the callback shares the previous one.
Both callback versions now return `1, 2, 3` and the worker gets 1.
[live-access.R](tests/native-thread/live-access.R) passed 24 times
and both detectors reported zero errors. All 156 suite checks passed.

### Header access

The same reasoning doesn't protect the **header**. In `sxpinfo_struct`,
`type`, `gp`, GC flags and `named` are adjacent nonzero-width bit-fields.
They are one C memory location. A session update of the reference count
can conflict with a worker's `TYPEOF`, even if neither ever changes the
payload. See [C11 draft N1570, sections 3.14 and 5.1.2.4](https://www.open-std.org/jtc1/sc22/wg14/www/docs/n1570.pdf).

The header now has zero-width bit-fields before `gp`, `mark` and `named`.
On Linux x86-64, `pahole` reports identical layouts to stock R for
`sxpinfo_struct` (8 bytes), `SEXPREC` (56), `VECTOR_SEXPREC` (48) and
`RCNTXT` (432). The stock-built native compatibility fixture passes.
Verify other ABIs separately. A reader and writer still cannot race on
the same field.

For each remaining mutation, fix it where the write originates.

* The session alone handles binding flags, environment caches and
  promise state. Worker code must avoid even incidental reads of those
  mutable flags on foreign objects.
* [live-references.R](tests/native-thread/live-references.R) changes the
  class of an environment while growing its hash table. Helgrind found
  1,112 conflicting accesses in 24 contexts. The worker asked for the
  length by following mutable hash chains. The session changed the
  object bit in the byte containing the type. The session now measures
  shared frames, reads their S4 flags and parks readers for a change
  to the object bit on a reference object. The same test now reports
  zero errors under both Helgrind and Memcheck.
* [live-strings.R](tests/native-thread/live-strings.R) exposed two
  conflicting accesses under Helgrind. `installNoTrChar` wrote the
  hash flag while `Seql` read encoding flags from the same byte.
  Workers now compute missing hashes without storing them. The session
  skips memoization while direct jobs exist. The same Helgrind run
  now reports zero errors.
* Lazy loading also wrote the object bit into an already interned
  string. A public `unserialize()` test reproduced the same conflict on
  strings and cached primitives. [serialize.c](src/main/serialize.c)
  now leaves both canonical headers intact. Helgrind went from 131
  reports in four contexts to zero on the extended string test.
* The session now defers automatic compilation of uncompiled closures
  while any direct job is outstanding. Both JIT flags and `BODY` are
  mutable. Checking only the submitted function would miss closures
  reached through a list or environment. Already compiled session code
  runs as usual. [live-concurrent.R](tests/native-thread/live-concurrent.R)
  checks that compilation resumes after the last job is reaped.
* Pause readers during session collection, including writes to the GC
  lists. Audit writes through macros, bytecode fast paths and raw data
  pointers in addition to the ordinary pointer-store barrier.

## Collect at the owner

The reason to share the heap is to keep addresses stable. The reason
to divide it into pages is to let a worker collect without asking who
else might hold pointers into those pages. Until publication, nobody can.

**Worker collection.** Keep `R_live_owns` and the current one-generation
collector. Small nodes occupy aligned 8 KiB pages of one size class.
Large allocations have individual entries in the ownership index. Trace
from the worker's roots, follow only private edges, reclaim dead large
objects and reuse freed cells. No session traversal, shared mark writes
or pool lock is needed. The index belongs to the worker, so no owner
field is needed in every `SEXPREC`.

Worker `gc()` reports private usage and peaks in R's usual units. Both
values of `full` collect the worker's single generation. Session
finalizers and verbose console output stay outside the worker.
[live-gc.R](tests/native-thread/live-gc.R) verifies peak reset, that
borrowed data is excluded, and that a returned closure still works
after collection on every allocation. Three different torture intervals
run concurrently. Neither the next job on the same thread nor the
session inherits the interval. Both detectors passed. A broader probe
combined methods, deparsing, mixed native and R statistics, conditions
and evaluation under six intervals. All six results matched serial R.

**Joint collection.** The pause around
[`RunGenCollect`](src/main/memory.c#L2077) now exposes live references.
A job that has read ten thousand successive values of `x` and retained
two need not keep all ten thousand alive.

1. Close admission and wait for active workers to finish or park at
   GC-safe points. A worker waiting for a session request is already
   parked. Protect request arguments until the session replies and the
   response until the worker takes it. Clear each slot after handoff.
   Never wait for a worker that is itself waiting for the session.
2. Enumerate the pending call, transfers and each stopped
   context. Use one explicit root visitor for local and joint collection.
   Include protection and bytecode stacks, contexts, promises, condition
   state, scratch allocations, caches (keys too) and temporary roots.
3. Walk reachable private nodes once with private marks and a preallocated
   worklist. On reaching a session pointer, hand it to the session's
   existing root visitor and stop that path. Never pass a private object
   to `FORWARD_NODE`, which would splice it into session generation lists.
   Clear temporary marks before resuming. No R evaluation during tracing.
4. Include finished jobs awaiting adoption. Their only live worker graph
   starts at the result, which may itself be a session pointer. On failure
   retain only the error to deliver. Resume after session GC, including
   cleanup on exceptional exits.

`R_live_execute` publishes the interpreter address on the job before
the first possible park and clears it before freeing either stack.
The session alone changes the task list. Once the reader count drops to
zero it can run `R_live_mark_job` without holding the pool mutex.
`live_mark_roots` and `live_trace` also serve private collections. The
worker reserves one worklist entry per possible cell as its heap grows.
This costs at least one pointer per cell at peak capacity. The session
reuses the worklist to remove just the marks it set.

[live-roots.R](tests/native-thread/live-roots.R) exposed two failures
with the old root vector. An unused lookup prevented finalization until
the job ended. A native call that cleared a list element allowed that
child to finalize while a worker still had it in a local variable. The
same test now observes both lifetimes, including a closure retaining a
private list and a session environment after the future is collected.

**Copy-on-modify after native writes.** A second failure survived the GC
fix. With `parent <- list(alias)`, a worker saved `parent[[1]]`. A native
`SET_VECTOR_ELT` removed that edge. R then considered `alias` unique and
an ordinary assignment changed the worker's saved vector. The worker
doesn't count each child it reads. While a direct job exists, the
session's reference-count barrier marks values displaced during native
calls as shared. This covers reentry before the native call returns.
It can also cause extra copies for values no worker saw. This preserves
the memory model without scanning private heaps at every native call.
The expanded root test exercises both evaluators, a full GC and a nested
callback. Both detectors passed the ordinary and full-GC cases. All
97 native-thread checks passed with the callback case included.

An abandoned direct job used to hold its arguments until a subsequent
pool operation drained the cleanup queue. Its finalizer still requests
cancellation. The session now reaps completed direct jobs at evaluator
checkpoints, including jobs with no consumers. If the last handle and
consumer are both gone, discard the private pages. The orphan test runs
ordinary R after cancellation and observes finalization without a wait
or an event loop.

**Independent session collections.** R already promotes survivors
of a young collection. Immediately afterwards, every object a worker
can currently reach in the session is old. How can a new session object
become visible to a worker before the next collection?

* A submission is protected by its call. A later handoff, including an
  environment lookup or an interned string, goes through the session.
  The session records these pointers in a temporary root table
  before sending them. The collector visits this C storage alongside
  `R_PreciousList`, avoiding a `CONS` per read.
* Below a stable aggregate the worker can follow ordinary edges. R's
  existing old-to-new barrier covers children of old objects. A mutable
  edge must be mediated by the session. If that invariant is interrupted,
  for example by an unaudited native call, require a joint collection
  before using this optimization again.

For a young-only pass, the session forwards table entries and clears
the table without reading the worker's stack, job result or heap.
Each interpreter has its own `R_in_gc`. A worker treats foreign nodes
as reference-tracked without reading the byte that also holds the
generation and mark bits. `R_live_prepare_gc` checks **each** pass as
`RunGenCollect` can escalate via `goto again`. A collection inside a
native call and the first pass after native code returns both trace the
parked workers. Keep auditing mutable edges as more operations are admitted.

[live-generations.R](tests/native-thread/live-generations.R) removes
the only binding to a list after two readers have extracted a child.
It checks the independent and joint counts in `thread_info()`, severs a
different list edge in a native call, and stresses string comparison
while the session collects unused strings.

**Queued calls.** The session already visits every active job during
collection. Trace its call, result box, predecessor box and `...`
there. This removes a vector and an entry on the preserved list per
direct job. The oldest call had to search past every newer one at
publication. In the [queue comparison](tests/native-thread/evidence/2026-12-17-89e5a0e47f/README.md)
cancelling 8,192 jobs in submission order fell from 489 to 26 ms.
In reverse order it took 26.5 and 26 ms. Enabling R's optional hash
table on the old build gave 29 and 27 ms. Releasing one worker and
waiting for all 8,192 identity calls to finish took 481 ms before
the change and 43.5 ms at `1157a55833`. A queued argument stayed
alive through young and full collections with only the continuation
reachable, then its finalizer ran after the child was dropped.
The root, generation, dependency and map tests each passed 20 times.

**Result handoff.** Trace from the result on the worker and drop empty
pages. Between finishing and adoption, the worker has relinquished the
pages and the job owns them. On the session thread, integrate the live
nodes into generation lists, account for bytes and outgoing references,
then install the result in the rooted future box before releasing inputs.
Only then may consumers run. A cancellation or abandoned job discards
unpublished storage after the worker stops. Multiple waits return the
same object, including the same environment or closure.

**Cycles through a result.** An environment can hold the future that
returned it. Keeping the result on R's preserved list until the future
was finalized left one task alive even after four collections and polls.
The future now protects its own result box. The scheduler holds the
invocation until publication. Each direct continuation holds its input
box, and snapshot inputs hold the boxes still awaiting conversion.
After the caller drops the handle, one `gc()` and `thread_poll()`
released the cycle in [live-dependencies.R](tests/native-thread/live-dependencies.R).
At width one, checking that the child is queued behind the blocker
avoids a polling loop that starved the worker under Memcheck. The test
passed 25 times and both detectors reported zero errors. The snapshot
dependency test passed 20 times, including a collection between dropping
the direct parent's handle and converting its result.

Adoption moves no vector payload. Its cost depends on surviving nodes,
pointer slots and pages. A numeric vector and a list with the same byte
size have very different traversal costs. A scalar can retain one page.
An identity call returning a shared argument retains zero worker pages.

`thread_info(job)[["peak_heap_bytes"]]` counts the largest private heap
before a sweep or publication. Between these points allocated pages
and large-vector storage can only grow. This excludes borrowed data,
stacks, GC bookkeeping and native library allocations. The benchmark
reports the largest job in each batch separately from process RSS.
With a 32 MB input the following measurements used three direct calls.

| Call | Peak private bytes | Adopted bytes |
| --- | ---: | ---: |
| Return the argument | 16,384 | 0 |
| Compute `x + 2`, drop it, collect and return a constant | 32,017,272 | 0 |
| Return `x + 2` | 32,008,240 | 32,000,048 |

I checked addresses with `lobstr::obj_addr` 1.2.2 using an ordinary
`rep(1.25, 2^20)`. The identity call returned the same address with zero
adopted bytes. Changing its first element on the worker returned a new
address with 8,388,656 adopted bytes and left the input unchanged. In a
second probe the caller replaced `x[[1]][1]` and collected while a worker
held the original list as an argument. Both the saved child and the
argument's child still had the old address. The worker's first lexical
read of `x` saw the new one. This is the distinction the design needs to
preserve.

## Where execution must stop

Make the decision at the operation actually reached. Resolving an alias
of `options` must give the same answer as calling it by name. A forbidden
operation in an untaken branch must cost nothing. Never retry failed R
code on the session thread.

[Native calls and shared state](doc/native-thread-effects.md) shows how
workers publish bindings and how opted-in native routines access them.

| Operation | First shared-heap implementation |
| --- | --- |
| Local promise | Force and memoize locally, including the normal recursion check. |
| Shared promise | Read a forced value. Only the session may fetch an original lazy binding from a loaded namespace. Reject unforced user promises. |
| Active binding or database-backed frame | Fail on access, before invoking user code. |
| Shared ALTREP | Read compact sequences by descriptor, deferred numeric strings by source and base attribute wrappers through the owner. Reject dispatch on other classes. |
| Symbol or string interning | Ask the session to look up or create the canonical object. |
| Package loading, process settings, connections, RNG or finalizers | Keep execution on the session. Reject worker operations that would use or change that state. |

**Collation.** A worker used to give a different answer to `"Z" < "a"`
after `icuSetCollate(locale = "ASCII")`. On the first comparison the
session now supplies its initialized ICU collator and comparison mode.
Subsequent comparisons use them directly. Conversion descriptors are
mutable, so each invocation owns and closes its own, including on error.
The session rejects `Sys.setlocale()` and `icuSetCollate()` until direct
jobs finish. [live-locale.R](tests/native-thread/live-locale.R) checks
first use, changes between batches and Latin-1 input. It passes Helgrind
and Memcheck.

Shared `...` is a list of promises. Looking up the list alone does
not authorize forcing an element. An enclosing `..1` or a forwarded
`...` used to reach `forcePromise` and set `PRSEEN` before a later
write barrier rejected the store. The caller then got a recursive
promise error on its own read. Now the session resolves the dots
environment and checks an individual shared promise only on demand.
[live-ownership.R](tests/native-thread/live-ownership.R) verifies that
the session can still force it and a later worker can use the value.

For `missing()`, follow local promises up to the first foreign promise.
The owner checks its expression and environment without evaluating it.
The session skips the usual shortcut of rewriting the binding cell
while a worker could be reading the dots list. The expanded call tests
cover nested missing arguments, supplied symbols, omitted defaults and
unused expressions forwarded across the map boundary. Both detectors pass.

**Compact sequences.** The session can expand an integer or double
range while a worker is reading it. The direct evaluator checks the
class by identity, uses its own [methods](src/main/altrep.c) and reads
only the three doubles in `data1`. It never checks `data2` for an
expansion. Length, indexing, summaries and copying for replacement
pass [live-boundaries.R](tests/native-thread/live-boundaries.R) on
increasing and decreasing ranges. The stock-built fixture checks that
the original remains compact. Arithmetic requesting a contiguous read
buffer expands a shared range once into the job's private storage.
The job keeps that buffer until it finishes. A private range can cache
its own expansion. A write requires duplication. The worker constructs
new ranges with the session's class identity, so the session takes over
dispatch at publication. Returning a million-element descending range
adopted two pages (16,384 bytes) for both integer and double results.
The fixture confirmed both arrived without an expanded buffer.

**Deferred strings.** The session lends the original pair of numeric
data and print settings until expansion completes. Any repair of that
pair replaces it. Workers convert the requested elements locally,
ignoring the session's partially filled cache. They use the finished
string vector if it already exists. The boundary test reads both ends
of a million-element conversion with less than 1 MB of worker heap,
preserves a previous `OutDec` and `scipen` and checks an expanded vector
after a native write. It passed Helgrind and Memcheck.

Workers also create deferred labels using the session's class. A
private write expands only the worker's object. Before this change,
returning `as.character(seq_len(8192L))` made 8,194 session requests.
With the base representation, 8,192 and 1,000,000 labels each took
13 requests and adopted 24,576 bytes on this build. The expanded
boundary test passed both detectors.

Subsets with missing or reordered indices retain the numeric source
subset and original print settings. In a prediction expression, `drop`
on a matrix product produced ordinary labels interpreted and deferred
labels compiled on both builds. With branch and replacement opcodes
available, `predict.lm` now executes as bytecode. The 60-fit comparison
produced identical RDS files on stock, serial and four workers.

`seq.int`, `sequence` and the three replication primitives use read-only
input pointers, including for counts and step sizes. Crossed factors
build their labels in the interpreter's temporary storage. The session
answers the length-check setting when either endpoint of `:` has multiple
elements. [live-sequences.R](tests/native-thread/live-sequences.R) tests
interpreted and compiled calls, factors, shared environments in lists,
and compact repetition counts that stay compact in the session. Both
detectors passed.

**Sorting.** Use worker builds of R's partial, quick and shell sorts.
Only a private duplicate receives writes. `median`, `rank`, `order` and
`sort` pass [live-sort.R](tests/native-thread/live-sort.R). Omit the
optional ALTREP sortedness hint on worker results. The session's radix
sort uses global work arrays and writes into string headers. The
[worker radix sorter](src/main/live-radix.c) instead permutes private
row indices, processing columns from last to first. Numbers use stable
low-byte-first passes. Strings split by prefix using a bounded work
stack. Scratch storage is 12 bytes per row plus column pointers and
the result.
[live-radix.R](tests/native-thread/live-radix.R) covers ties, signed zero,
NA and NaN, integer limits, mixed directions and long strings. A separate
seeded comparison of 600 three-column orders matched stock R. Both
sort tests passed Helgrind and Memcheck.

Snapshot workers already run the session sorter in their own interpreter.
They rejected the result on transfer. The bridge now accepts the integer
permutation with class `c("grouping", "integer")` in either direction.
[grouping.R](tests/native-thread/grouping.R) passes in snapshot mode,
including group ends, maximum size and mixed keys. The snapshot radix,
native policy and bridge tests also passed.

**Grouping.** The direct evaluator first rejected the grouping mode
of `radixsort`. Work from the first column to the last, splitting only
ties from earlier columns. Keep one extra byte per row to mark group
ends. Use the same two-byte rounding as the session for doubles.
An already ordered string run compares bytes. Reverse a strictly
decreasing run. Otherwise group strings by identity, then order the
groups by their first input row. Both passes are stable and the worker
leaves the session's string headers alone.

The first version separated equal bytes with different encoding labels
even in a sorted run. The expanded test now agrees with R in both
orders. A separate seeded comparison of 2,400 inputs with up to five
columns matched stock R with interpreted and compiled callers.
For 200,000 rows with 100,000 two-row ties, insertion sort on groups
of up to 16 cut the median time from 72 to 6 ms with a numeric second
key and from 40 to 7 ms with a character key. Compact integer, double
and character columns stayed compact in the session while the worker
collected at every allocation. Helgrind and Memcheck reported zero
errors for the direct grouping and sorting tests.

**Data frames.** Read the compact row count directly. Row selection
can copy data-frame attributes only to a private destination, including
when called through `.subset2`. The tests in
[live-dataframes.R](tests/native-thread/live-dataframes.R) build frames,
select duplicate rows and columns, modify one of the resulting columns
and check that the input is unchanged. They exercise automatic and
explicit row names, `head`, `tail`, `subset`, `transform`, `lengths` and
factors in concurrent compiled and interpreted calls. Both detectors
passed.

[live-groups.R](tests/native-thread/live-groups.R) compares grouped
data-frame and vector splits, `table` with missing values, numeric
bins, `findInterval` and elementwise extrema with the serial results.
It checks that shared compact inputs stay unexpanded on the session.
Both detectors passed.

**Attribute wrappers.** Adding names to a long vector can make R wrap
the vector. Even a read-only pointer request can change which vector
the wrapper holds. The session uses `R_thread_vector_data` to select
the payload and the object that owns it. For locked storage only the
wrapper gets an extra reference. Worker accessors act on that payload
and leave attributes on the original object. A borrowed pointer keeps
its storage rooted until the invocation ends. Both detectors pass on
the seven base wrapper types, including a native pointer request
before and after a worker read. `names()` on a private environment
runs locally. The session enumerates shared frames and reads reference
attributes. It returns the requested names or attributes as an ordinary
borrowed vector, without forcing active bindings in the frame.

**Session native calls.** Preserve the outermost native scope in
[context.c](src/main/context.c), including nonlocal exits. Parking
prevents concurrent access, but a native callback can replace a child of
a list and run GC before returning. The worker must publish its own
reference to that child. A safe point for a native writer is stricter
than one for GC. No worker may resume with an invalidated data pointer,
length or binding location. Finish such a read section first, servicing
pending worker requests as needed to reach that boundary. No cache stores
a raw payload pointer or binding location. Reject a reentrant wait for
parked work.

**Worker native calls.** Direct `.Call` and the `DOTCALL` instruction
share a check in [dotcode.c](src/main/dotcode.c). The session verifies
the registered address, name and fixed arity against the same DLL's
`R_ThreadSharedMethods_v1` table. It retains each DLL until publication.
`thread_info(f)[["native_calls"]]` counts authorizations. The snapshot
table `R_ThreadCallMethods_v1` only covers isolated library copies.
[live-dll.R](tests/native-thread/live-dll.R) verifies identity with a
stock-built routine, both dispatch paths, denied calls, unloading,
cancellation and a stale symbol. Both detectors pass.

The same authorization now covers `.External` and `.External2`.
Registration alone does not distinguish their C signatures. Separate
tables attest to the convention, including explicit variadic entries.
The stock-built fixture returns the current worker frame and counts
arguments. It rejects swapped conventions, a different name at the
same address, wrong arity and stale handles without entering C.

The stock-built fixture also constructs calls and tagged lists under
private GC torture. A fresh head can have a borrowed tail. All eight
pairlist setters check ownership of the specific cell they will change.
Before that check a no-op write to the shared cell succeeded. All eight
now fail before mutation. Helgrind and Memcheck passed the fixture.

The first audited variadic routine is `stats::complete.cases`. It now
builds against public headers and accesses dimensions with the typed
element reader. An existing edge case compared the first row name of
a zero-column data frame with the number of cases from another input.
[live-cases.R](tests/native-thread/live-cases.R) reproduces that
argument-order discrepancy, also observed on stock R. Both paths
now check the length of the row names. Mixed columns, private GC
torture and errors passed Helgrind and Memcheck.

The public C functions in the [direct native contract](doc/native-threads.md#package-author-opt-in)
now route through `R_live_api` when the worker TLS pointer is set.
The partial link binds this table to the worker implementations. Inline
calls in the serial evaluator stay direct. This matters even in base R.
A precision warning from `lgamma` reached the public `Rf_warning` and
tried to evaluate a handler on the session stack. The public warning and
error functions now preserve the supplied call, select worker handlers
and apply the usual newline rule. [live-warnings.R](tests/native-thread/live-warnings.R)
compares a near-pole warning with serial R. The stock-built fixture reads
the original DLL's initialized state. Three concurrent native calls
each created 36,000 vectors, collected privately and transferred
11,232,048 bytes on x86-64. The test also covers native errors, local
handlers, cooperative cancellation and rejected writes through `REAL`
and `SET_VECTOR_ELT`. Memcheck and Helgrind reported zero errors.
The first bundled user is [stats](src/library/stats/src/init.c).
Its registered density, probability and quantile routines use
numeric tests, coercion and attribute copying through the same table.
[live-stats.R](tests/native-thread/live-stats.R) exercises interpreted
and compiled callers with compact, empty, logical, missing and named
matrix inputs, and checks errors, warnings, arity and unchanged RNG
state after denied draws. Both detectors passed.

The [covariance code](src/library/stats/src/cov.c) used `Defn.h` for a
floating-point type. That also inlined direct reads and writes to
the session protection stack. It now uses the public R headers.
`nm -u cov.o` confirms the references to `R_PPStack*` are gone.
`var`, `sd`, `cov` and `cor` use the current interpreter for scratch
storage, dimensions and attribute access. Both detectors passed the
expanded statistics test and the stock package's rejected writes
through `INTEGER`, `LOGICAL`, `Rf_setAttrib` and `SHALLOW_DUPLICATE_ATTRIB`.

The [QR solver](src/library/stats/src/lm.c) reads shared dimensions with
`INTEGER_RO`, makes private copies for Fortran to overwrite and uses
the active interpreter's `R_alloc` stack for scratch space. Both
`.Call` paths restore that stack on return. [live-regression.R](tests/native-thread/live-regression.R)
compares `.lm.fit`, `lm.fit` and `lm.wfit` for rank-deficient designs,
multiple responses and zero weights. It also checks a compact response
under private GC torture. Memcheck and Helgrind reported zero errors.

**Nested optimization.** The L-BFGS-B driver returns to its caller
to evaluate the objective and gradient. [The public test](tests/native-thread/optimization.R)
starts a second fit on the second objective evaluation. Even serial
R 4.6.2 returned the starting point `(0, 0)` with convergence code zero
instead of the minimum `(2, 3)`. Each [driver invocation](src/appl/optim.c)
now owns its optimizer and line search state. Per-thread storage alone
would still corrupt nested calls. The nested and unnested results match.
For 160 unnested fits with varying bounds, dimensions, memory settings
and gradients, the serial and four-worker results serialized identically
to stock R.

The shared stats registrations now admit `optim`, `optimHess`, `optimize`,
`uniroot` and both integration drivers. Optimizers use the calling
interpreter's protection stack, including the proposal callback in
simulated annealing. A callback can return a borrowed value. Read
only the requested scalar and protect the result across access or
coercion. Memcheck and Helgrind passed the expanded test. A six-job
run with private `gctorture2(11L)` also passed.

The session [loads LAPACK](src/main/lapack.c) on a worker's first
request. It checks the installed dispatch table against the audited
module's export and pins the DLL until publication. Applying a shared
QR factorization uses private reflectors on either thread because some
implementations overwrite them temporarily. [live-lapack.R](tests/native-thread/live-lapack.R)
checks real and complex solves, decompositions, concurrent QR reuse,
error recovery, blocked unload and subsequent unload and reload. Both
detectors passed with bundled LAPACK. In a serial comparison of 1,500
80-by-80 factorizations, hoisting output pointer access out of the
element loops brought Cholesky back to about 120 ms on both builds.
External BLAS and LAPACK implementations still need separate testing.

The stock-built [native fixture](tests/native-thread/live-dll.R)
exposed a hole in the writable-pointer policy. Complex and raw vectors
could bypass it, as could the numeric element setters. All typed data
pointers now use one read or write path after their type checks.
Exported element accessors use the worker's ALTREP methods and reject
foreign stores. The test checks writes to private copies, rejection on
shared objects and an unexpanded million-element range. Both the DLL
and LAPACK tests passed Helgrind and Memcheck after this change.

All 1,256 stock exports keep their symbol types. Both routing symbols
are hidden. Package authors must audit every transitive R API call.
Unlisted functions may still enter session code. Mutable exported
globals, retained pointers, arbitrary callbacks and writes to borrowed
inputs are excluded. No runtime check can make an arbitrary C pointer
store safe.

## One scheduler for the R API

Keep [threads.R](src/library/base/R/threads.R) small. Migrate one
operation at a time, preserving an explicit detached path for callers
that want isolation. Never switch execution models on an error.

* **Expressions.** By default the session wraps the
  expression in a closure with no formals and `envir` as its enclosing
  environment. Existing call machinery creates the private frame.
  `background({ g })` returns the closure as data. There is no free-variable
  scan. [live-expressions.R](tests/native-thread/live-expressions.R)
  demonstrates that `background(add(x))` can look up `x` later than
  `background(add, x)` and checks a first lookup after execution begins.
  It passes under both Helgrind and Memcheck.
* **Maps.** Width one keeps `do_lapply`. By default
  each batch calls the range version in [apply.c](src/main/apply.c)
  in a private frame with the original `X` and `FUN`. The session combines
  lists in input order, restores names and cancels only sibling jobs on
  failure. [live-map.R](tests/native-thread/live-map.R) first failed on
  environment identity. It passes, including returned closures, unused
  dots and an error while another slot spins.
  Only the waiting caller can force a dot and only if the promise
  belongs to that map. The original promise caches its value across
  batches and returned closures. A failing argument unwinds through
  the caller's handlers. Cleanup wakes the reader and cancellation
  releases any other readers waiting for dots. A blocking wait inside
  the argument fails because all slots could be waiting for it. Both
  detectors pass on the expanded test. The existing
  [map.R](tests/native-thread/map.R) and [lapply-compat.R](tests/native-thread/lapply-compat.R)
  pass in separate sessions with the direct option enabled.
* **Collecting map results.** At `b5cdc1cb51`, forty four-worker maps
  of 200 increments left 640 task records for GC. With one unrelated
  future, [map.R](tests/native-thread/map.R) counted 13 live tasks
  after one three-worker map and 25 after two on both paths. The
  session now holds the scheduler references for the duration of
  `threadMap`. It uses one protected list for direct result boxes
  and then for the values in input order. Snapshot batches restore
  their values only once. Both paths use the same completion order
  and condition delivery as ordinary waits. Cleanup covers submission,
  lazy arguments and nonlocal exits from warning handlers. Only the
  unrelated future remained after each successful map. The expanded
  test passed 25 times per evaluator, including a nested map in a
  warning handler. A host callback collected inside a direct map in
  40 runs of [live-map.R](tests/native-thread/live-map.R).
* **Waiting in a map warning handler.** At `21929c140c` the first
  batch signalled a warning and the others needed a lazy argument
  before they could release their slots. In the handler, a nested
  map, `wait()` and `wait_any()` each reached R's elapsed time limit.
  A parked worker now records its request until cancellation or
  delivery. Every blocking session wait checks those workers. Only
  promises from the requesting map's own dots can be forced. Ordinary
  checkpoints still leave them alone. All three handlers returned and
  the caller evaluated the argument once, including a full GC.
* **Dependencies.** A direct `then(f, fun, ...)` now evaluates its
  extra arguments in the caller and waits in the scheduler. Each child
  keeps the parent's adopted result rooted until it finishes.
  A child uses that exact value as its first argument, including `NULL`,
  a symbol, an environment or a closure. [live-dependencies.R](tests/native-thread/live-dependencies.R)
  checks a chain at width one with the intermediate handles collected.
  Only snapshot consumers request conversion. A failed conversion signals
  an error at the affected wait and leaves direct readers alone, as
  [live-conditions.R](tests/native-thread/live-conditions.R) checks with
  an external pointer.
* **Dynamic waits.** The worker now asks the session for `resolved(f)`,
  `thread_status(f)` or `wait(f)` only when execution reaches the call.
  The answer goes through the same handoff table as a lexical lookup.
  A published direct result keeps its identity and visibility. If a
  direct producer started earlier, park the reader until publication.
  A job that has already left its evaluator can also finish publishing.
  While parked, the reader holds its slot and contributes roots to a
  joint GC. It does no polling. The session requeues its request at
  publication or unlinks it on cancellation. Running waits strictly
  decrease in start order, so one producer can always run. Reject
  `wait()` on queued or later running jobs. Use `then` to avoid occupying a slot.
  A snapshot needs one session wait first for reconstruction and warning
  delivery. Snapshot expressions retain their scheduler edges.
* **Selecting a future.** A direct worker can call `wait_any()` on a
  list. The worker and session use the same completion order, including
  errors and cancellation. The first occurrence of a repeated handle
  wins. If none has completed, at least one must satisfy the progress
  rule for `wait()`. Any member can then finish first. Park the reader
  with its own list of handles so a native writer can replace elements
  of the original list. Check the list again only when the completion
  sequence changes. Selecting an index leaves the results untouched.
  [live-wait.R](tests/native-thread/live-wait.R) exercises a two-input
  expression, a chain retained only by suspended frames, sibling
  cancellation and cycle rejection. The direct evaluator first rejected
  `threadWaitAny`. The expanded test passed 80 times with interpreted
  and compiled callers. Memcheck and Helgrind reported zero errors.
  The shutdown test exits from a native callback with one producer
  and readers parked in both `wait()` and `wait_any()`.
  In the session a host can run a callback while `wait_any()` processes
  events. The stock-built fixture removes the only handle from an
  ordinary list and calls `gc()`. The handle's finalizer used to run
  inside the callback. Keep the original elements alive through the
  wait, as for a suspended worker. The combined test passed 100 times.
  Both this test and [live-idle.R](tests/native-thread/live-idle.R)
  reported zero errors under Memcheck and Helgrind.
* **Selecting a captured future.** A snapshot worker starts only after
  all captured inputs succeed. It can read their completion order
  directly from the scheduler. Keep the input index when the first
  `wait()` caches a local value so `wait_any()` still works after GC.
  [dependencies.R](tests/native-thread/dependencies.R) first failed at
  `threadWaitAny`. It passed 24 times with interpreted and compiled
  callers, repeated handles, a map with both types of parent and a
  check that selection leaves a large result unallocated in the worker.
  A cancelled input still prevents the child from running.
* **Completion.** Direct jobs now enter a FIFO in `RT_PUBLISHING` on
  worker exit or queued cancellation. The session adopts or drops the
  heap and releases the call before `finish_task_locked` signals readiness,
  assigns the completion sequence and advances dependents. A per-future
  descriptor therefore needs the session to run. The pool descriptor
  wakes it for requests and handoffs. [live-completion.R](tests/native-thread/live-completion.R)
  holds publication at a replacement callback, waits for the next task
  to start, then checks readiness before and after a session poll.
  The session and direct worker selected the same cancelled snapshot
  ahead of two unpublished direct jobs in 19 runs.

### The event loop has to service requests too

The standard console and `Sys.sleep()` can let workers read the tables
while `select()` blocks. The read interval surrounds the temporary SIGINT
handler. Both the normal return and the interrupt path close the interval
before running R code. [The lifecycle test](tests/native-thread/lifecycle.R)
holds a reader open, waits for a second job to complete and interrupts
the sleeping session. After a rebinding and GC, the reader returns both
the object it held and the one it finds on the next lookup.

A worker waiting for a session operation cannot signal completion. A host watching
only `thread_events()$fd` can therefore sleep forever. Integrate the
session wakeup pipe (`thread_event_fd()` without a future) as well.
On readability let the session run `thread_poll()`. Use the completion
set for delivering results to subscribers. Keep reactive updates and
HTTP responses on the session.

[events.R](tests/native-thread/events.R), [event-sets.R](tests/native-thread/event-sets.R)
and [event-load.R](tests/native-thread/event-load.R) now run with both
evaluators. The first direct run stalled with 21 pending jobs. The test
expected returning from a function to drop its event set. Each direct
expression still referred to the frame holding the set and the running
job. Removing both bindings lets GC finalize the handles and release
the only slot. All three tests passed 12 times in each mode, including
two independent subscriptions to each of 512 jobs. Helgrind and
Memcheck reported zero errors on the direct runs.

**Repeated registrations.** `thread_events()` used to copy a growing
R list on every registration of the same future. At `7c5edd9e9b`
quadrupling registrations from 256 to 1,024 more than doubled the
peak Vcells per registration on both paths. The set's R handle now
protects one slot per future. Each new value links to the previous
one. Polling detaches the ready slots and fills a single result list
in registration order for each future. Workers still touch only the
scheduler records. The host reuses one descriptor across polls.

The earlier `pending()` read the length of an environment. A worker
that read zero, waited for a producer and checked again still saw
zero after the host registered that producer twice. It now reads
the scheduler count under the pool lock. [live-wait.R](tests/native-thread/live-wait.R)
observes zero then one. Both data values survive removal of the
session binding and a full GC. The worker leaves the descriptor
readable for the host.

Submitting `background(g)` inside `later::run_now()` now works with
later 1.4.8. Even the very first submission closes admission before
the task becomes runnable. [live-native.R](tests/native-thread/live-native.R)
checks that the job and its continuation stay queued through an inner
callback, a collection and a native write. The normal return and nonlocal
exit paths both release the pause. A blocking wait inside that scope
still fails. Helgrind reported zero errors on the expanded test.

The [host fixture](tests/native-thread/live-idle.R) submits a job in the
same native frame that calls `poll()`. The base C callable
`R_ThreadWait_v1` releases the pause around the blocking system call
and lets workers read bindings directly. The loop with 4,096 additions
performs the same 12,292 lookups as with `wait()`. Previously each one
woke the host. Now all run on the worker. The host regains control only
after workers have parked and R has marked the objects they borrowed.
The callable cannot release a pause held by an enclosing native frame.
See the
[host contract](tests/native-thread/integration/README.md) and
[later 1.4.8 patch](tests/native-thread/integration/later.patch).

The [two-descriptor test](tests/native-thread/live-host-events.R)
first timed out in the stock-built fixture. Adding an already finished
future woke only the event set. The fixture now passes both descriptors
to `poll` on the native stack. It drains that first event, then reuses
the same set for three batches of nine continuations. Each batch reads
a new shared value. Every pair of registrations arrived in order and
no jobs remained after collection.

The same host can collect before each return to R. A worker reads an
option holding an environment and wraps it in a list. This still needs
one reply from the session. The host removes the option and collects
before the worker can consume the reply. On the next wakeup it collects
again before adopting the list. Both the pending reply and the finished
list keep the environment alive. Its finalizer runs after dropping the
list and the future.

With two slots the host also runs a producer and a reader. The
reader calls `wait_any(list(sibling, parent))` where the sibling
depends on the parent. The host keeps neither input handle. It
releases the parent only after the reader parks and collects at each
wakeup. On the previous build the worker rejected `threadWaitAny`.
The reader now selects position 2, reads the environment and passes
it on to a continuation. Its completion event delivered the original
environment in 20 runs. Both detectors reported zero errors.

The [blocking test](tests/native-thread/integration/direct-loop.R) timed
out with stock later even with both descriptors watched. It passed
three times with the patch built by stock R. One instrumented run
needed 43,440 watcher registrations for 40,960 additions. Clearing the
cache at every native return also cleared an answer delivered during
that callback. Preserving rooted values across the pause reduced this
to 116–130 registrations in five runs. The fixture now compares lookup
counts with and without a blocking host and gets the same count.

The same `later` callback now starts another batch after draining
the set. The unmodified loop timed out. With the patch, 12 runs
each on the build tree and a fresh install completed all 72 batches.
Each batch read its own weight and needed 106–140 registrations for
40,960 additions. Collection released all tasks.

Both [package patches](tests/native-thread/integration/README.md)
now watch the pool and completion descriptors with one registration per
active loop. Their new blocking tests timed out with a completion-only
watcher. They pass after servicing the pool first. Local fork commits
are `3cebaad0` in Shiny and `b57eff5` in Plumber. Reapplying the
patches to the listed parent revisions reproduced the changed files.
Stock R built later, Shiny and Plumber in a private library. The native
test files for both packages and Shiny's skill tests pass. The loopback
server completed 32 direct HTTP jobs plus their direct hooks, 384
snapshot requests, reactive rendering, cancellation and error responses.

## Where to resume

An opted-in routine calling `Rf_GetOption1` uses the same option lookup
as worker R code. [The test](tests/native-thread/live-options.R) covers
the warning policy, a session value and an absent key.

Direct workers use the ordinary `file.path()` primitive. Its buffer
already belongs to the worker through the `paste()` implementation.
[The string test](tests/native-thread/live-strings.R) checks recycling,
coercion, UTF-8, empty inputs and an invalid separator.

For a worked example of the [native call contract](doc/native-threads.md#package-author-opt-in),
see the [package experiments](tests/native-thread/integration/packages/README.md).
The rlang predicates needed only registration. The matrixStats median
routine requested a writable pointer even when reading a shared input.
Its patch keeps the matrix shared across workers and uses private scratch
storage. Both packages build with stock R 4.6.2.

The [random seed regression](tests/native-thread/live-access.R) exercises
an ALTREP callback that passes the old seed to a worker. Since
`88ea74c8e9`, `PutRNGstate` reuses only plain integer vectors. Check
other in-place writes for callbacks between the uniqueness check
and the write.

Start each change with a failing public R example. Check which evaluator
runs the example, including the byte-compiled version. Follow the
[test guide](tests/native-thread/README.md#build-and-run) to run the
suite on this branch with fixtures built by stock R 4.6.2. Update this
section as you go. Commit the public tests, implementation and results
together with `PROJECT.md`.

### Remaining work

1. **Copy-on-modify.** Check the remaining places where R decides to
   reuse an object and can call back into R before writing to it.
   If the callback shares the object with a worker, the worker must
   retain the value it received. See the
   [replacement examples](#a-counterexample-to-checking-uniqueness-only-once).
2. **Concurrent evaluation.** Run [live-concurrent.R](tests/native-thread/live-concurrent.R)
   under Helgrind to check for races on [object header fields](#header-access),
   shared flags and writable C statics when workers evaluate the same closure.
3. **Garbage collection.** For each new shared read, check that a young
   collection keeps the value alive while the worker holds it. See
   [live-generations.R](tests/native-thread/live-generations.R).
4. **Scheduling.** Continue the [scheduler migration](#one-scheduler-for-the-r-api)
   for expressions, parallel maps, dependencies and host event loops.
   Use the [regression suite](tests/native-thread/README.md#coverage)
   to check both direct and snapshot evaluation.

### Current validation

The [0.1.3 preview at `668a9d7600`](doc/native-thread-validation.md#direct-workers)
passed all 160 native-thread tests in the Ubuntu 24.04 x86-64 package,
a minimal build and a UBSan build. All 29 package checks passed under
`make check-all`. Memcheck still reports errors with the isolated
snapshot loader. In the [bootstrap profile](tests/native-thread/evidence/examples-668a9d7600/README.md#what-changed)
workers handled all 14,429 operations in a repeated eight-worker map
directly, even without a serial call to initialize method dispatch.

### 0.1.2

The Ubuntu 24.04 x86-64 [distribution build](tools/native-threads/README.md)
of 0.1.2 at `0a637ae952` passed all 160 native-thread checks, including
the optional tests with an existing R 4.6 library. Upstream `make check-all`
passed with `Status: OK` for all 29 base and recommended package checks.
The demos counted 14 more base functions and `datetime2.R` printed a
platform-specific time zone label. The installed build also passed checks
for X11, Tcl/Tk, memory profiling and installation alongside stock R
with rig.

Eight workers made 12,800 shared updates in interpreted and compiled
code. A further 16 cases exercised publication under forced collection.
Helgrind and Memcheck reported zero errors on a concurrent replacement
test with `tracemem()` and `Rprofmem()` active in the session. See the
[validation notes](doc/native-thread-validation.md) for measurements
and limitations.

In a [separate comparison of 200 packages](tests/native-thread/compatibility/README.md),
both interpreters loaded the same 102 shared libraries and saw identical
registrations for 2,949 native routines. All 200 selected operations
matched stock R in the session both before submitting work and after
`wait()`. Two packages encountered the restriction on changing the
locale when loaded and used during a job. Of the same
operations, 31 succeeded on direct workers in 0.1.1, 0.1.2 and the
0.1.3 preview, up from 27 in 0.1.0. The four additional matches were
calls in withr, askpass, globals and jquerylib.

### Earlier builds

The distribution based on `88ea74c8e9` registered `print.thread_future`
in base's S3 table and passed 158 checks on x86-64. On ARM64, a
full-system QEMU guest built R under Ubuntu 24.04. A clean guest
installed the Debian package and an unprivileged user ran the
[distribution checks](tests/native-thread/distribution.R) through both
`R` and `Rscript`, started eight workers and ran the
[homepage comparison](doc/native-threads-site/compare.R). The build
guest also passed the snapshot tests in
[thread-core.R](tests/native-thread/thread-core.R). For each architecture,
the R installation in the Docker archive matched the extracted Debian
package. These checks did not exercise Docker Desktop on a Mac.

After changing `vapply()`, all 157 checks passed. The map test passed
six times at each of the four JIT levels. Both detectors reported
zero errors on it and concurrent evaluation. The session and direct
jobs matched 30 stock results with interpreted and compiled wrappers,
including empty inputs, named matrices and two 1,048,581-element
ranges. The shared library retained all 1,256 stock exports and types.

After resuming grouped reads, all 157 checks passed. The environment
and generation tests each passed 12 times at JIT levels zero and
three. Memcheck and Helgrind reported zero errors on both tests and
on concurrent evaluation.

All 157 checks passed after each `mget()` change. The environment and
generation tests each passed 15 times at JIT levels zero and three.
Both detectors reported zero errors on these tests and concurrent
evaluation. Upstream `make check` passed at `7f7dfc070f` with the
existing `grid.Rnw` note.

Both recursive traversal changes passed all 157 checks, 24 repeated
map tests and both detectors. The replacement checks covered all
four JIT levels.

All 157 checks passed. The blocking host test passed 20 times at
each of JIT levels zero and three. Helgrind and Memcheck each
reported zero errors on it.

RStudio and Positron's Ark passed the [embedding test](tests/native-thread/integration/README.md#embedding-hosts)
with both an out-of-tree build and a fresh install of the runtime at
`e2068829f1`. The old test rejected both paths because it looked for
a particular directory name. Both hosts now check the R home reported
by the selected `Rscript` and rejected a deliberately different path.
RStudio shared 800,000 bytes of input. Ark took a detached snapshot.
The blocking `later` loop, Shiny and Plumber package tests and loopback
tests also passed, including 32 direct and 384 snapshot jobs.

All 156 checks passed after moving subscription data into the event
set. `event-sets.R` and `event-load.R` passed 12 times per evaluator.
`live-wait.R` passed 30 times. Both detectors reported zero errors
on the event-set and direct wait tests. Reusing 45 slots three times
under `gctorture2(7L)` retained the order of all four registrations
per future and released every task.

All 156 checks passed with recursive maps. `live-map.R` passed 12
times at each of JIT levels zero and three. Helgrind and Memcheck
reported zero errors on it. The shared library retained all 1,256
stock exports with their original types.

All 156 checks passed with direct `ls()`. The environment and reference
tests each passed nine times at JIT levels zero and three. Helgrind and
Memcheck reported zero errors on both tests.

After grouping frame reads, all 156 checks and upstream `make check`
passed with the existing `grid.Rnw` note. The environment test passed
12 times at each of JIT levels zero and three. Both detectors reported
zero errors on the environment, generation and concurrent tests.

All 156 checks passed with direct environment mapping. The environment
and generation tests each passed 16 times. Helgrind and Memcheck
reported zero errors on both tests and the concurrent evaluation test.

After installing fixed apply symbols at `9b363fda48`, all 156 checks
and upstream `make check` passed with the existing `grid.Rnw` note.
`live-map.R` passed at all four JIT levels. Both detectors reported
zero errors on the direct map, concurrent and generation tests. All
1,256 stock exports retained their types.

The nested waits passed all 156 checks. [live-map.R](tests/native-thread/live-map.R)
passed 20 times at each of JIT levels zero and three. Memcheck and
Helgrind both reported zero errors on this test.

All 156 checks passed after changing how the session collects batches.
Memcheck and Helgrind each reported zero errors for the direct runs
of `map.R`, `live-map.R`, `live-wait.R`, `live-concurrent.R` and
`live-generations.R`.

The [native-thread suite](tests/native-thread/run.sh) passed all 156
checks after the host callback fix and on the earlier clean build at
`d529f82e83`. This includes 26 scripts on both paths and the unchanged
CRAN package binaries. Upstream `make check` passed on both builds with
the existing `tools` example note about `grid.Rnw`. The shared library
retained all 1,256 stock exports with their original types.
At `1157a55833`, Memcheck and
Helgrind each reported zero errors for the direct root, dependency,
generation, map, concurrent evaluation, dynamic wait and GC torture
tests.

The loop change and direct `wait_any()` each passed the earlier 148
checks. Empty polling loops in `live-access.R` could starve either
thread under Memcheck. Queue the reader behind a job
that requests status from the session. The revised test passed 12
times. Memcheck and Helgrind reported zero errors for it and
[live-concurrent.R](tests/native-thread/live-concurrent.R). Upstream
`make check` passed at `b5f7b32eee`, `d7bfd60af1`, `ae4adf0219` and
`d529f82e83` with the existing `grid.Rnw` note.

The expression and map
tests failed on the old default for a late read and environment identity.
The compatibility tests explicitly select snapshots and still assert
submission-time capture, storage costs and dependency scheduling.
Fresh branch and stock builds use the same
Linux/glibc shared-library configuration. The two fixture packages were
built by stock R. Upstream `make check` passed on both builds at
`a9a11e278a` with the same `tools` example note about `grid.Rnw`.
At `d7bfd60af1`, [the serial comparison](tests/native-thread/run-serial-comparison.py)
ran stock, candidate, candidate with four idle direct workers, then
the reverse order. Each batch ran in a fresh process. The idle run
checks that four distinct workers ran and the queue drained before
timing. All 14 results per workload matched stock in each mode.

| Median elapsed time divided by stock | No pool | Four idle workers |
| --- | ---: | ---: |
| Arithmetic | 1.024 | 1.003 |
| Closures | 1.019 | 1.019 |
| Allocation | 1.040 | 1.053 |
| Vector arithmetic | 0.980 | 0.978 |
| Environment lookup | 0.777 | 0.780 |

The [lookup comparison](tests/native-thread/evidence/2026-12-17-d7bfd60af1/README.md#environment-member-lookup)
isolates the change to compiled `e$x`. The bytecode evaluator already
has the symbol. Passing it straight to `R_findVarInFrame` avoids a
conversion to a string and a second search for the symbol. Five million
reads took 175 ms, 227.5 ms with the C changes in `568710d8e8` reversed
and 225 ms on stock R. Interpreted `$` took about the same time on both
builds. Compiled `e[["x"]]` took 6.6% longer than stock in this run.

At `c084f8b954` the [native-thread suite](tests/native-thread/run.sh)
passed all 113 checks, including the CRAN binary and export
tests. Memcheck and Helgrind reported zero errors for direct roots,
dependencies, generations, concurrent cold package lookups and S3
dispatch. A three-worker probe with `gctorture2(10)` in the session
retained nested lists and closures across requests and waits.

The [interactive guide](doc/native-threads-guide/README.md) now starts
with direct calls, maps and copy-on-modify on either thread. Compare
a one-parent continuation with a dynamic wait and a snapshot join.
The offline browser check ran all 19 copied examples
with the candidate and checked layout at four widths. It also checks
the 69-row median download against selected stock, direct and tiny-map
results. The rendered comparison draws on 345 parallel observations
and 210 serial observations. Keep the direct and snapshot examples
explicit while both paths exist.
The [implementation notes](doc/native-threads.md) now separate
the shared heap from the isolated loader. Direct calls now read
`Sys.time()` and process-wide `proc.time()` through worker primitives.
[live-time.R](tests/native-thread/live-time.R) exercises both clocks,
arithmetic and subsetting through a DST transition. It passed Helgrind
and Memcheck. Calendar conversion stays on the caller.

**Random streams.** [live-random.R](tests/native-thread/live-random.R)
first failed on `set.seed`. The worker build of [RNG.c](src/main/RNG.c)
now allocates generator state only when a job supplies a seed. MT uses
an explicit state vector and local cursor. L'Ecuyer-CMRG uses the same
per-job storage. Error, cancellation and success all release it. The
session's global `.Random.seed` binding is excluded from shared lookup.
Both generators matched serial weighted and unweighted draws, including
large indices. The test passed Helgrind and Memcheck. Seven continuous
generators in the original stats DLL use this stream through the public
RNG API. Indexed protection and scalar numeric coercion also follow the
active interpreter. With a cached Box-Muller variate in the caller,
direct jobs produced the expected inversion draws and the next 30
caller draws were unchanged. Both detectors passed the expanded test.

**Integer overflow in stats.** A large Poisson draw exposed an
uninitialized read in the conversion of an unfinished integer vector.
[random-overflow.R](tests/native-thread/random-overflow.R) reproduced
nine Memcheck errors in three contexts in stock R and in the branch.
The one-, two- and three-parameter samplers now convert only the
initialized prefix, including missing values, then continue filling
the double vector. Memcheck reports zero errors on the corrected build.

**Console boundary.** A diagnostic in Mathlib can reach `REprintf`.
The stock-built [fixture](tests/native-thread/fixtures/nativecompat/src/compat.c)
confirmed that a registered direct routine could also print through
the session's ordinary output connection. Both variadic entry points
now terminate direct jobs before accessing a connection, static output
buffer or host callback. The session still owns console output.

**Distribution parameters.** Binomial, beta, gamma, hypergeometric
and Poisson generators reused mutable setup variables across draws.
[rngcache.h](src/nmath/rngcache.h) groups them per generator stream.
Serial R retains one cache and each seeded direct invocation owns
another. This also covers distributions that call those generators.
The expanded random and DLL tests passed both detectors. A separate
comparison of 24 seeds in each of two generators against pristine
R produced identical serialized draws and final seeds (5.1 MiB).
The standalone Mathlib build and its test program also passed.

**Same public tests on both paths.** [run.sh](tests/native-thread/run.sh)
also runs members, conditions, warnings, lapply compatibility, map,
local scope, time, distributions, inline bindings, width, visibility,
completion, scheduler, text, table, LAPACK, linear and generalized
linear model tests, optimization, grouping, the three event tests,
utilities, reductions and GC torture with direct evaluation enabled.
Each must start workers and leave the isolated pool empty. All 26 passed.
[utils.R](tests/native-thread/utils.R) resolves the lazy `head` binding
in both evaluators. Only the snapshot can force a copy of a local
promise with the same name. [reductions.R](tests/native-thread/reductions.R)
checks that direct jobs use no snapshot storage and snapshot jobs
share their input without a worker copy. Both tests and
[gc-torture.R](tests/native-thread/gc-torture.R) passed ten runs per
path. Memcheck and Helgrind reported zero errors on the direct runs.
The [GLM test](tests/native-thread/glm.R)
compares coefficients, predictions and family callbacks, passing a
fitted model both to the session and on to another worker. The shared
stats table includes the three logistic link routines and binomial
deviance. They read through `REAL_RO` and write private results.
The direct stats table covers the two-, three- and four-argument
math families except signed ranks and Wilcoxon, which have mutable
tables. Multinomial draws normalize private probabilities. The stats
and random tests passed both detectors after this expansion.

Keep the detector results for isolated interpreters separate. On this
host a single snapshot `background(42L)` reproduces Memcheck reports
in 150 contexts on both the review build and the current build, starting
in libc initialization under `dlmopen`. The mixed tests are not clean
under Memcheck. No suppression was applied to the direct tests.

On Ubuntu glibc 2.39 with Helgrind 3.22, the long direct bytecode
test also reported a condition-variable signal inside
`__pthread_cond_wait_common` at `pthread_cond_wait.c:516`. The stack
starts at `pthread_cond_timedwait`. An independent two-thread C loop
with a locked signal and an already-expiring locked timed wait
produced the same diagnostic for all 11 timeouts in 10,000 iterations.
Keep these reports visible and distinguish them from data races or
an unlocked application signal. Memcheck passed the bytecode test.

**Build both sides together.** Changing `RLiveJob` exposed an incremental
build bug. The worker objects knew about `Rlivecontext.h` but the session
resolver still read the old offsets and crashed on its first request.
The Linux make rules now share header dependencies. A dry run with
`make -n -W /absolute/path/to/src/include/Rlivecontext.h libR` in the
build's `src/main` verifies that both copies rebuild. Replace a loaded
test library by renaming a new file or finish the tests before installing it.

The tighter Helgrind schedule (`--fair-sched=yes --scheduling-quantum=1000`)
now reports zero errors on `live-strings` and `live-concurrent`. The latter
reported accesses to the pool's cancellation flag with relaxed C atomics.
These were already atomic. The flag now uses sequential consistency for
both worker paths. Cancellation, completion and scheduler tests pass.

### Timing

Use `thread_info(future)` after completion for the number of
session requests, elapsed time on the first and all round trips, and
time spent collecting private pages. The pool reports cumulative
`park_seconds` to reach a checkpoint, then `gc_pause_seconds` and
`native_pause_seconds` with the readers parked. A nested collection
counts towards the enclosing call. Per-job times overlap. These clocks
are read only during direct work. Helgrind and Memcheck report zero
errors in the updated generation test.

The [shared benchmark](tests/native-thread/shared-benchmark.R) runs
the same work as a map and as 24 individual jobs. The
[matched measurements](tests/native-thread/evidence/2026-12-17-d7bfd60af1/README.md)
include all samples and the build configuration. On six physical cores,
median milliseconds per workload at `d7bfd60af1` were as follows.

| Work | Stock | Width 1 | 2 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Add an argument | 66 | 65 | 35 | 19 | 16 | 15 |
| Read a free variable | 245 | 249 | 125 | 84 | 60 | 59 |
| Allocate and index lists | 70 | 81 | 67 | 38 | 35 | 35 |
| 40 maps of 200 increments | 3 | 4 | 11 | 14 | 27 | 39 |

Width one uses serial `lapply`. The explicit and lexical loops each
do 3,145,728 additions. The four-worker future versions made 48 and
3,120 requests respectively. The latter spent 35 ms across all jobs
waiting for them. At this width the median batch of 500 synchronous
identity calls took 15 ms. Returning the same 32 MB input from 100
jobs retained no worker pages. Computing one new vector transferred
32,000,048 bytes. A deliberate full GC held readers for about 15 ms.
Tiny maps cost more at every parallel width.

At `d529f82e83` the [batch comparison](tests/native-thread/evidence/2026-12-17-d529f82e83/README.md)
held the width at four and changed only the number of batches. Four,
eight and sixteen batches took 6, 9 and 15 ms on the tiny maps. For
3,145,728 additions spread evenly over 192 elements they took 13,
13.5 and 14 ms. Concentrating the same work in the first 48 elements
gave 49, 26 and 14 ms. Keep four batches per worker so all four workers
can share that prefix.

The [collector comparison](tests/native-thread/evidence/2026-12-17-b5cdc1cb51/README.md)
kept that split. At width four, forty tiny maps left 640 completed
tasks at `b5cdc1cb51` and none at `21929c140c` on both paths. Median
extra Vcells at the session heap peak fell from 73,172 to 30,970
for direct maps and from 83,372 to 41,770 for snapshots. Median
elapsed times were 13 and 13.5 ms for direct maps and 8 ms for both
snapshot builds. The even and busy-prefix direct maps took 14 ms each
on both builds.

The [apply comparison](tests/native-thread/evidence/2026-12-17-d8baa3d40c/README.md)
measured the two fixed symbols separately. At width four, forty tiny
maps took 15 ms at `d8baa3d40c` and 10.5 ms at `9b363fda48`. One
direct job running 512 iterations of all three apply loops took 23
and 11 ms respectively. Requests fell from 1,599 to 63. Stock took
3 ms for the maps and 4 ms for the loop.

In the [environment comparison](tests/native-thread/evidence/2026-12-17-3f274c96e9/README.md)
a direct job reading 4,096 bindings with `as.list()` took 58.93 ms
at `3f274c96e9` and 0.66 ms at `426e8a6471`. Applying `identity`
to each binding with `eapply()` took 62.83 and 4.01 ms. Stock R ran
the functions in the session in 0.19 and 1.62 ms respectively.

The [mget comparison](tests/native-thread/evidence/2026-12-17-7f7dfc070f/README.md)
selected 4,096 keys. Median elapsed time fell from 58.61 ms at
`7f7dfc070f` to 0.89 ms at `de2a92d93f`. With the first key missing
and a constant `NULL` default it fell from 58.92 to 0.82 ms. Stock
R took 0.43 and 0.42 ms in the session. A second run reproduced the
request and peak root counts for every case at 512 and 4,096 keys.

The [event comparison](tests/native-thread/evidence/2026-12-17-7c5edd9e9b/README.md)
timed 4,096 registrations followed by one poll. On one completed
future this took 94.21 ms at `7c5edd9e9b` and 7.20 ms at `e2068829f1`.
Polling alone rose from 0.07 to 0.19 ms. Across 4,096 distinct
completed futures the combined time fell from 18.41 to 7.67 ms.

The free-variable map at width four took 84 ms here and 64 ms in the
[earlier run](tests/native-thread/evidence/2026-12-16-c084f8b954/README.md).
Three more runs in fresh processes gave medians of 84, 66 and 65 ms.
Keep those repeats separate from the table.

The new counters showed a pause even during pure R submissions.
`classgets` treated the new future's external pointer as potentially
shared. Initialize its object bit before registration, while it cannot
have a reader. [live-pool.R](tests/native-thread/live-pool.R) now
checks that queuing a ninth call leaves `park_seconds` unchanged. It
passed 12 times. At four workers, the 24-job argument batch went from
0.35 ms spent parking to zero and the 1,000 submissions from 9 to 6 ms.
Ordinary changes to reference objects still go through the pause.

Compiled `GETVAR` did a preliminary lookup even with inline frames off.
If a binding was absent the session received two requests, with an
opportunity to change the result in between. The expanded bytecode
test now checks that an absent free name is looked up once in both
evaluators. Removing this extra search reduced the four-worker lexical
map from 85 to 63 ms and its one-worker future batch from 322 to 227 ms.

Measure end-to-end time, cold lookup latency, peak memory, adopted
bytes and time paused for GC or native calls. Compare the same total
work against stock R and one direct worker. Measure serial performance
with no pool and with an idle pool. Keep snapshot results separate.
