\name{background}
\alias{background}
\alias{wait}
\alias{resolved}
\alias{cancel}
\alias{wait_any}
\alias{then}
\alias{mtlapply}
\alias{thread_status}
\alias{thread_info}
\alias{thread_event_fd}
\alias{thread_events}
\alias{thread_poll}
\alias{print.thread_future}
\title{Experimental Native Thread Evaluation}
\description{
Evaluate supported R functions and expressions on native OS threads
within one process. This experimental backend requires Linux, glibc, and a
shared build of R. It is not a general-purpose replacement for existing
parallel frameworks.
}
\usage{
background(expr, ..., envir = parent.frame(), shared = TRUE)
wait(future)
resolved(future)
cancel(future)
wait_any(futures)
then(future, FUN, ...)
mtlapply(X, FUN, ...)
thread_status(future)
thread_info(future = NULL)
thread_event_fd(future = NULL)
thread_events()
thread_poll()
}
\arguments{
  \item{expr}{A name bound to an R closure, a function supplied with
    arguments, or an unevaluated expression.}
  \item{envir}{The lexical parent for a direct expression, or the environment
    from which a snapshot captures dependencies.}
  \item{shared}{May the worker borrow storage from the main interpreter?
    Use \code{FALSE} to copy inputs before they reach an event loop.
    Snapshot expressions submitted inside a native callback copy
    automatically. Direct calls wait for the callback to return.}
  \item{future}{A future from \code{background} or \code{then}. For
    \code{thread_info} and \code{thread_event_fd}, \code{NULL} selects the pool.}
  \item{futures}{A list of futures.}
  \item{FUN}{A function, or a specification accepted by \code{match.fun}.}
  \item{X}{The input to parallel application.}
  \item{...}{Arguments to a background function or additional arguments
    passed to \code{FUN}.}
}
\details{
The pool size is controlled by \code{options(threads = n)}, with a default of
two and a prototype limit of eight. The caller starts the native threads.
Direct calls do not load isolated interpreters. Snapshot jobs initialize
these on the pool threads and require sufficient glibc loader capacity.
Submission returns a future while the main interpreter can continue.

\strong{Function calls.} In \code{background(f, x)}, the submitting
interpreter evaluates the supplied arguments once. The worker calls
the closure or builtin using those values. Special forms that take
unevaluated arguments cannot be submitted this way.
A bare name bound to a closure, as in
\code{background(g)}, calls it with no arguments. To return the closure
itself as an expression, use \code{background(\{ g \})}.

\strong{Direct expressions.} Expressions and parallel maps use the shared
heap by default. In \code{background(f(x))}, the worker looks up both
names when it runs. Each expression gets a fresh frame with \code{envir}
as its parent. Use \code{shared = FALSE} to take a detached snapshot of
an expression. The compatibility option \code{options(threads.direct = FALSE)}
selects snapshot evaluation for expressions and parallel maps. Explicit
function invocations always use the shared heap. An error never causes
the expression to run again in another interpreter.

These calls use the session heap. Free variables are resolved through the
actual enclosing environments each time execution reaches them. A read
that races with an assignment may see either value. A worker can continue
using a value it already obtained after the binding changes.
Pass a value as an argument to select it at submission. A worker can
modify its own frames, install active and delayed bindings, lock them
and return a closure over them.

\strong{Shared state.} An environment passed as an argument keeps its
identity. A direct worker can assign any value it produces to an
ordinary binding in a shared environment, including \code{.GlobalEnv}.
The session applies each assignment or removal separately. For example,
two workers evaluating \code{out$n <- out$n + 1L} can read the same
value of \code{out$n}. Use \code{wait} to order dependent operations.
A completed write survives a later error or cancellation. To publish
only after success, use \code{out$result <- wait(job)} in the caller.

Workers can use \code{lapply}, \code{vapply}, \code{mapply} and
\code{rapply} to iterate within a job.
Direct workers can list names with \code{ls} or \code{objects}
without reading the bindings. They can also use \code{eapply} and
\code{as.list} on private and shared environments. For a shared
environment the session reads the selected bindings under the same
rules as a lookup by name.
Hidden bindings are skipped unless \code{all.names = TRUE}.
With \code{mget}, the worker can request several named values from a
shared frame together. A function supplied in \code{ifnotfound} runs
on the worker before the next lookup.
\code{getOption} and \code{options} read and update the session's
options. This includes \code{warn}. Negative values suppress unhandled
warnings, values of two or more convert them to errors, and zero and
one queue them for delivery at \code{wait}. The expression limit and
partial matching warning settings used by the evaluator are copied at
submission. Use \code{file.path} to join path components. Only the
session can change the working directory.

This experimental path supports a subset of base operations and requires
\code{shared = TRUE}. It rejects access to shared active bindings,
forcing unforced shared user promises, assignments to the session's
\code{.Random.seed}, writes through a user database,
method calls on shared ALTREP objects other than base compact sequences,
deferred numeric strings and base attribute wrappers over supported storage,
and arbitrary native callbacks. A registered \code{.Call} routine
may explicitly opt into concurrent use of the loaded DLL through
\code{R_ThreadSharedMethods_v1}. The corresponding tables for
\code{.External} and \code{.External2} are \code{R_ThreadSharedExternalMethods_v1}
and \code{R_ThreadSharedExternal2Methods_v1}. The session checks the
routine and its argument count and prevents unloading until publication.
Supported \pkg{stats} operations include linear models, binomial and
Poisson regression, optimization and numerical integration. R callbacks
run on the worker performing the computation.
The session can fetch lazy exports and their private helpers from
namespaces that are already loaded. Load a package in the caller
before referring to it on a worker. The session handles shared updates
and lookups that require its help at safe points. A long native call
in the session can delay progress.
Ordinary errors and warnings run worker-local handlers. An uncaught
error runs exit actions and retains its message and classes at \code{wait}.
Unhandled warnings are delivered at the first session wait. Cancellation and
unsupported runtime operations terminate evaluation directly.
The worker can format numeric and complex values and deparse ordinary
expressions. It leaves messages untranslated by default. Calls to
\code{Sys.time()} read the wall clock. \code{proc.time()} reports
process-wide CPU usage and elapsed time since R started. Calendar
conversions that can change the time zone remain on the caller.
For \code{sample}, \code{sample.int} and supported random draws such
as \code{runif} and \code{rnorm}, call \code{set.seed} in the job
first. Mersenne-Twister and L'Ecuyer-CMRG are available with the
default normal and sample kinds. The stream belongs to the invocation.
Workers cannot read the session's \code{.Random.seed} binding.
Each parallel call to \code{FUN} starts unseeded, including when a worker
handles several inputs. For a reproducible map, seed each call using the
input index.
Calls to \code{gc()} collect the invocation's private heap and report its usage.
Both values of \code{full} collect its single generation. Verbose output
is unsupported. GC torture settings also belong to one invocation.
While direct jobs are active, the session cannot change the locale or
reconfigure its ICU collator.
Indexing a compact range does not expand it in the session. An operation
requiring contiguous data can allocate a private buffer for the job.
The session defers automatic compilation of uncompiled closures while
direct jobs are outstanding. Existing compiled code can still run.
The worker uses bytecode for supported arithmetic, calls, indexing and control flow.
It evaluates the stored expression for a body containing other instructions.
The choice is made before that body begins execution.
During a native callback the runtime parks direct readers. A callback
can submit direct calls, inspect completion and request cancellation.
Direct jobs stay queued until the outermost native callback returns.
The callback cannot block on unfinished work while readers are paused.
A non-local exit also releases the pause. The debugger runs only in
the session. During default element or attribute replacement, a coercion
method or handler cannot submit shared work or block on an unfinished job.
The session defers requests for new bindings until the replacement ends.
For a direct predecessor, \code{then} takes a closure or builtin and evaluates its
extra arguments in the caller at submission. The worker receives the
original result as its first argument after the session adopts it.
Only snapshot consumers require a snapshot of that result. Failure to
create the snapshot leaves direct consumers and \code{wait} unaffected.

A direct worker can call \code{resolved} and \code{thread_status}.
It can read a published direct result with \code{wait}, or wait for
an earlier running direct job or a result awaiting publication.
This occupies one worker until the result is published. For example,
after submitting two direct calls, a direct expression can combine
their values with \code{background(wait(a) + wait(b))}.
Calling \code{wait} on a queued job, the current job or a later
running job fails.
Use \code{then} to schedule work after another job without occupying
a worker. For a snapshot result,
call \code{wait} in the session first to reconstruct it and deliver warnings.

A direct worker can use \code{wait_any} to select a completed future.
If all are unfinished, at least one must be an earlier running direct
job or a direct result awaiting publication. Any member can then finish
first. Selection leaves the value, warnings and errors for \code{wait}.

At one thread, \code{mtlapply} uses the ordinary \code{lapply} evaluator on
the calling thread, including its side effects. At higher settings it
divides the indices into batches. Calls should be independent.
The caller receives batches as they finish and releases their task
records before returning the list in input order. If the map exits early,
it requests cancellation of its unfinished batches.
By default, batches read the original \code{X} and
\code{FUN}. The calling interpreter evaluates each argument in \code{...}
on first demand, once across all batches. Unused arguments stay lazy.
If a warning handler waits for another job or runs a nested map, the
caller can still evaluate arguments needed by the outer batches.
An argument cannot block on another job while workers wait for its value.
With \code{threads.direct = FALSE} the batches share one snapshot of \code{X},
\code{FUN} and \code{...}. A worker may evaluate a delayed argument once
per batch.

\strong{Snapshots.} In the isolated evaluator captured bindings are
immutable snapshots. Worker-local environments and
ordinary local mutation are supported. Large materialized atomic vector payloads
are shared through local headers. Large ordinary character vectors share an
index of string bytes and encodings. Workers intern requested strings locally.
Metadata, small constants and certain ALTREP values are copied.
Unexpanded compact sequences retain their compact
representation. Results can share worker payloads without serialization.
Several jobs reading the same materialized vector retain one buffer.
Returning a vector keeps that buffer alive independently of other inputs.
Large lists of plain scalars of one numeric, logical, complex or raw type
are packed on first capture. A subsequent read creates local elements on
demand, and a list write materializes a private vector. When all batches
of a parallel map produce packed lists of one type, the returned list
reuses those buffers without copying their contents into the caller.

Workers use the upstream evaluator and private collectors. S3 dispatch uses
worker-local methods. A user-defined generic with a literal call such as
\code{UseMethod("label")} also captures \code{label.*} method bindings
from ordinary lexical frames, including \code{label.default}.
Supported values include data frames, tables, numeric summaries, factors, dates,
formulas, linear and generalized linear models, their summaries,
QR decompositions and eigendecompositions.
Application classes, S4 dispatch, native extension
calls, process effects and dynamic name lookup are restricted. Local
\code{eval} and \code{get} can see bindings captured from the caller and
bindings local to the worker. In a default lexical lookup, a literal first
argument to \code{get}, \code{get0}, \code{exists} or \code{do.call} requests
capture. This also works for \code{mget(c("x", "y"), inherits = TRUE)}.
Computed names and quoted expressions alone do not request capture.
Unsupported operations signal errors. Existing
native packages remain usable serially subject to the experimental runtime's
validation limits.

Workers resolve base, \pkg{stats} and \pkg{utils} functions against
their private namespaces and S3 tables. This includes \code{head} and
\code{tail} on vectors, matrices and data frames. Process effects and
file access remain restricted.

Workers have access to the distribution's LAPACK module and selected
registered \pkg{stats} routines. Supported operations include covariance,
many probability distributions, complete cases, least-squares fits
and binomial and Poisson regression.
The R functions supplied to \code{optim}, \code{optimize}, \code{uniroot}
and \code{integrate} run in the worker that makes the call.
For example, a worker can evaluate \code{stats::sd(x)},
\code{stats::lm(y ~ x, data = df)} and \code{solve(m)}.
Each worker resolves its own routine addresses. A threaded BLAS can
start a separate pool in each interpreter. Consider limiting its thread
count before starting R.
Other packages may explicitly declare self-contained registered \code{.Call}
routines in a versioned table exported by their DLL. A worker loads a private
copy of the DLL without the package's R or DLL initialization hooks.
See \file{doc/native-threads.md} for the package author contract.

Call \code{set.seed} with an explicit integer seed inside each job before
sampling or drawing random numbers, for example with \code{sample},
\code{runif}, \code{rnorm} or \code{rbinom}.
Workers support Mersenne-Twister and L'Ecuyer-CMRG with default normal and
sample kinds. Each job and each parallel invocation of \code{FUN} starts
unseeded and does not use \code{.Random.seed} in the caller. For reproducible
parallel maps, seed each call to \code{FUN} using the input index.

A literal \code{pkg::name} can also capture an already resolved R export
from a loaded namespace. Resolve the function and its dependencies in the
caller first. Workers import these values for the current task without
loading the package namespace. Active bindings, unresolved package
promises, arbitrary native symbols and private package lookups are
unsupported. Calling a function once on representative input often
resolves its lazy dependencies.

Every future captured by a snapshot expression is a dependency, including
futures inside lists and closures. The expression runs once they all
succeed, without occupying a worker while it waits. This applies even
to references inside branches that may never run. Use \code{wait} to
read each value. Repeated waits within the job return the same local
value. In a snapshot, \code{wait_any} reports which input completed
first without reconstructing its value. All inputs must still succeed
before the job runs. The job cannot cancel or return a captured future.
\code{then} applies a function to a predecessor's value and inherits
its input sharing policy. Nested worker submission is unsupported. Cancellation is
cooperative and may be delayed by a long primitive.

\code{thread_event_fd(future)} returns a borrowed integer file descriptor.
It becomes readable when the future succeeds, fails or is cancelled, even if
it finished before registration. Keep the future alive while watching the
descriptor. Do not read or close it. The descriptor stays readable until the
future is finalized. Without an argument, the descriptor signals pool
activity. The normal R input handler and \code{thread_poll} drain only the
pool descriptor.

While the session waits, direct workers can look up ordinary bindings
themselves. When the session runs other code, lookups can queue for it
to handle. The session also publishes results.
An event loop must also watch \code{thread_event_fd()} and call
\code{thread_poll()} on readability. A job's own descriptor and its event
set signal completion after the session has adopted or discarded the result.

Use \code{events <- thread_events()} to watch many futures with a single
descriptor per set. Watch \code{events$fd} for readability. Register
each future with \code{events$add(future, data = future)}. The set retains
the future and the supplied data until \code{events$poll()} returns the
data for completed futures. Polling never blocks and leaves unfinished
registrations in the set. A future can have multiple registrations in the
same set or in independent sets. Keep the set alive while watching its
descriptor and never read or close the descriptor directly.
A direct worker can call \code{events$pending()} to count distinct
futures in the set, including completed futures awaiting delivery.
Call \code{add} and \code{poll} in the session.

Before unaudited main-thread native callbacks, readers of main-interpreter
memory pause at evaluator checkpoints. For snapshots, R copies each retained
buffer once and redirects readers to the copy before allowing the native
call to proceed. A long primitive or a native routine holding a raw pointer
across an R callback can delay this step until it returns.
With \code{shared = FALSE}, the worker can keep running during these callbacks.
In snapshot mode a submission from a native callback takes a detached snapshot
automatically, including a call to \code{mtlapply}. In direct mode
a parallel map inside such a callback fails because it would block.
Live custom
connections or custom-allocated vectors still prevent submission.

The pool cannot be reused after a fork. Loader namespaces live until process
exit. The GNU/Linux launchers reserve glibc loader capacity for the pool if
\env{GLIBC_TUNABLES} is unset. An embedding host may need to reserve additional
static TLS and namespace capacity before process startup. See the source-tree
document \file{doc/native-threads.md} for build instructions and limitations.
}
\value{
\code{background} and \code{then} return a \code{thread_future} external pointer.
\code{wait} returns the result with the expression's original visibility,
including on repeated waits, or signals a \code{thread_error}. Ordinary
list-based errors retain their original classes, call, message and fields
when those fields can cross the bridge. Tracebacks are not collected.
Cancellation signals \code{thread_cancelled}. If a predecessor failed or
was cancelled, the dependent signals \code{thread_dependency_error}.
Both inherit from \code{thread_error}.
The first \code{wait} on a future signals that job's unhandled warnings
on the calling thread before returning the result or signaling an error.
Subsequent waits on the same future do not repeat these warnings.
A dependent job consumes only its predecessors' values. Their warnings
remain available to the first caller-side wait on each original future.
\code{resolved} returns whether the future is terminal, and \code{cancel}
returns whether a request was accepted for a nonterminal future.
\code{wait_any} returns the one-based position of the earliest completed future
in the supplied list, or \code{NULL} for an empty list. Failed and cancelled
futures count as completed. A repeated future uses its first position.
\code{mtlapply} returns an ordered list with input names preserved.
\code{thread_events} returns a list containing the borrowed descriptor
\code{fd} and functions \code{add}, \code{poll} and \code{pending}.
\code{pending()} counts distinct watched futures. \code{poll()} returns
a list with one element per completed registration, in unspecified order
across futures. Registrations of one future retain their original order.
\code{thread_status} returns a status string. \code{thread_info()} reports
pool size, slots enabled for snapshot work (\code{snapshot_workers}),
pending work, live task records (including retained futures),
the current bytes of pinned main-interpreter
storage (\code{pinned_bytes}), current buffers copied or packed by
the main interpreter (\code{snapshot_bytes}) and cumulative bytes copied at native
boundaries (\code{detached_bytes}). While direct jobs are outstanding,
\code{young_collections} counts session collection passes that leave
workers running and \code{joint_collections} counts passes that trace
parked workers. Both counts are cumulative across jobs.
\code{park_seconds} totals elapsed time waiting for readers to stop.
\code{gc_pause_seconds} and \code{native_pause_seconds} measure the
subsequent time parked for session collections and native calls.
A collection inside a native call counts towards that call once.
\code{thread_info(future)} reports
shared payload and snapshot bytes at submission and completion, the
one-based worker index and \code{worker_copy_bytes}. The latter counts
bytes copied when a worker obtains writable access to a borrowed view
or materializes the pointer array of a character vector or packed list.
Duplicate headers can share a lease. The count excludes allocations for
newly computed values.
Per-future totals can count the same buffer
in more than one job.

For a direct invocation, \code{direct} is 1. \code{waiting} is 1
while the worker is suspended in \code{wait} or \code{wait_any}. \code{lookups}
counts requests to resolve bindings in session environments. Local reads
require no such request. \code{peak_roots} counts the most
distinct session objects lent to a job
between session collections, excluding the initial call. \code{collections}
counts private garbage collections, excluding the final scan for surviving
objects. \code{bytecode} counts entries into the worker bytecode evaluator.
\code{native_calls} counts direct native calls authorized by the session.
For a finished direct job, \code{requests} counts all shared operations,
including interning and ordinary reads handled while the session waits.
\code{session_requests} counts the subset that needed the session thread.
With no future, \code{thread_info()} reports cumulative totals for both
counters across completed direct jobs, including \code{mtlapply} batches.
\code{first_request_seconds} measures the first request, if any.
\code{request_seconds} totals elapsed time for all requests, including
scheduling delays. \code{collection_seconds} totals time in private
collections. These times for different jobs can overlap.
After a successful call, \code{adopted_pages} counts small-object pages
retained by the session and \code{adopted_bytes} includes these pages and
the separate allocations for large vectors, including their headers.
For a finished direct call, \code{peak_heap_bytes} measures the maximum
private heap size in the same units, including temporary objects. It
excludes stacks, collector metadata and native library allocations.
Borrowed objects contribute zero bytes. These direct counters are
\code{NA} for snapshot jobs.
}
\examples{
\dontrun{
options(threads = 2L)
f <- background({ total <- 0; for (i in 1:100000) total <- total + i; total })
g <- then(f, function(x) x / 100000)
wait(g)
a <- background(sum(1:100))
b <- background(sum(101:200))
wait(background(wait(a) + wait(b)))
mtlapply(1:4, function(x) x * x)
out <- new.env(parent = emptyenv())
job <- background({
    out$values <- list(x = 1:4, total = sum(1:4))
    NULL
})
wait(job)
out$values
mtlapply(1:4, function(i) {
    set.seed(i)
    mean(stats::rnorm(10000L))
})

f <- background(sum(1:1000000), shared = FALSE)
later::later_fd(function(ready) {
    if (isTRUE(ready)) print(wait(f))
}, readfds = thread_event_fd(f))

events <- thread_events()
events$add(background(1L, shared = FALSE))
events$add(background(2L, shared = FALSE))
on_ready <- function(ready) {
    stopifnot(isTRUE(ready))
    for (job in events$poll()) print(wait(job))
    if (events$pending()) later::later_fd(on_ready, readfds = events$fd)
}
later::later_fd(on_ready, readfds = events$fd)
}
}
\keyword{programming}
