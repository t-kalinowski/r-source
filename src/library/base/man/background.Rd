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
Use \code{mtlapply} to apply a function to independent inputs on native
threads. Use \code{background} to start a job while the caller continues,
\code{then} to schedule a dependent job and \code{wait} to get the result.
The experimental backend runs in one R process on Linux with glibc.
}
\usage{
background(expr, ..., envir = parent.frame())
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
  \item{expr}{An expression, the name of a zero-argument R closure, or
    a function to call with the supplied arguments.}
  \item{envir}{Environment in which to find the function, or the lexical
    parent of the expression's evaluation frame.}
  \item{future}{A future returned by \code{background} or \code{then}.
    For \code{thread_info} and \code{thread_event_fd}, \code{NULL} selects
    the pool.}
  \item{futures}{A list of futures.}
  \item{FUN}{A function or a specification accepted by \code{match.fun}.}
  \item{X}{A vector or list, as for \code{\link{lapply}}.}
  \item{...}{Arguments for the function passed to \code{background}, or
    additional arguments for \code{FUN}.}
}
\details{
Set the maximum number of active workers with \code{options(threads = n)}.
The default is two. This prototype accepts integers from one to eight.
Maps and futures use the same pool, which grows on demand.

\strong{Parallel application.}
At one thread, \code{mtlapply} calls the ordinary \code{lapply} evaluator
in the calling session. At higher settings, each worker takes the next
available index after finishing its current input. The order of execution
can vary. The result has the same order and names as \code{X}.
Inside a worker, \code{mtlapply} runs all its inputs on that worker.
This leaves parallelism to the outer call and works with a full pool.
Before processing any inputs, the caller evaluates all supplied
arguments in \code{...} once in call order. This includes unused arguments,
even at width one or with empty input. If an argument raises an error, no
work is submitted. If the map exits early, R requests cancellation of its
unfinished work.

\strong{Expressions and arguments.}
In \code{background(f(x))}, the worker looks up both \code{f} and
\code{x} when it evaluates the expression. Each expression runs in a
fresh frame with \code{envir} as its parent. A bare name bound to a
closure, as in \code{background(g)}, calls it with no arguments. To
return the closure itself, use \code{background(\{ g \})}.

In \code{background(f, x)}, the caller selects the function and evaluates
the supplied arguments once, at submission. The worker calls the closure
or builtin with those values. Special forms that expect unevaluated
arguments cannot be called this way.

\strong{Shared state.}
Workers read free variables in the actual enclosing environments.
A read that races with an assignment may see either value. A worker
can keep using a value after a binding changes. Ordinary R
copy-on-modify semantics apply. Environments retain their identity.
A worker can assign any value it produces to an ordinary binding
in a shared environment, including \code{.GlobalEnv}.
The session applies each assignment or removal separately. For example,
two workers evaluating \code{out$n <- out$n + 1L} can read the same
value of \code{out$n}. Use \code{wait} to order dependent operations.
A completed write survives a later error or cancellation. To publish
only after success, use \code{out$result <- wait(job)} in the caller.

\code{getOption} and \code{options} read and update the session's
options. This includes \code{warn}. Negative values suppress unhandled
warnings, values of two or more convert them to errors, and zero and
one queue them for delivery at \code{wait}. The expression limit and
partial matching warning settings used by the evaluator are copied at
submission. Changes to the working directory or process environment
with \code{setwd} or \code{Sys.setenv} affect the whole process.

\strong{Random numbers.}
With the default \code{options(threads.rng = "auto")}, call
\code{set.seed} once before submission to reproduce a computation.
Each nonempty map, future and continuation reserves six uniform draws
from the caller, even if no random numbers are used or the job is
cancelled. Each input position gets its own L'Ecuyer-CMRG stream.
The assignment is independent of scheduling and worker count, including
a map with one thread. It differs from drawing serially with \code{lapply}.
An empty map consumes no draws.

R and native routines using the R random number API draw from the same
stream. A call to \code{set.seed(i)} inside the function resets its
stream, using the submitting generator by default in automatic mode.
Using the same seed in every call repeats the same sequence.
The supported generators are Mersenne-Twister and L'Ecuyer-CMRG.
With \code{options(threads.rng = "explicit")} there is no reservation.
Set a seed in each invocation before drawing or calling an unreviewed
native routine on a worker.

Code that explicitly reads or replaces the global \code{.Random.seed}
binding opts into the session generator for the rest of that invocation.
This lets packages save, swap and restore the seed. A subsequent draw
can require exclusive access and can affect the caller's stream.

\strong{Dependencies.}
\code{then} applies a closure or builtin to the predecessor's value
followed by its extra arguments. The caller evaluates these arguments
at submission. A continuation uses no worker until its predecessor
succeeds.

A worker can submit a child with \code{background} or \code{then}.
The child can run alongside its caller or outlive it. The same rules
for supplied arguments and enclosing environments apply at each level.
When a worker waits for its own queued child, it can run the child in
its own slot, even with only one worker. For a continuation, the wait
follows unfinished predecessors first.

Workers can inspect futures using \code{resolved} and \code{thread_status}
and read any published result with \code{wait}. A worker can also wait
for a result awaiting publication or a job that started before it.
It cannot wait for itself, form a cycle, or wait for an unrelated job
that is still queued or started later. A worker holding exclusive
access cannot block on an unfinished job. If all inputs to \code{wait_any}
are unfinished, at least one must be eligible for a wait. Selection
leaves the value, warnings and errors for \code{wait}.

Both the session and workers can call \code{cancel}. Cancelling a
waiting job also cancels a child it is running in the same slot.
A child running on another worker continues independently.
Cancellation is cooperative. A long primitive can delay it.
}
\section{Supported operations}{
Workers support a subset of base R. They can create private frames
and closures, use local active and delayed bindings, and call
\code{lapply}, \code{vapply}, \code{mapply} and \code{rapply}.
A worker can inspect the function behind a shared active binding.
It cannot implicitly invoke the getter or setter during concurrent
execution or write through a user database. Supported shared ALTREP
objects include base compact sequences, deferred numeric strings and
base attribute wrappers over supported storage.

A namespace requested through \code{::} can be loaded by the session.
Loading it before submission keeps initialization out of the job.
Forcing an unevaluated shared user promise, parsing source and some
operations on process state require exclusive access. Other interpreters
pause at safe points until the current future or map input finishes.
Effects already performed are never replayed.

\strong{Native code.}
With the default \code{options(threads.native = "auto")}, ordinary
package binaries can use \code{.Call}, \code{.External}, \code{.C}
and \code{.Fortran}. By default R runs unreviewed routines on the
session's operating system thread with exclusive access, using the
job's evaluation context and allocation area. Other workers resume
after that call returns. If an operation needs the session allocator, peers
stay parked through the end of that future or map input.
After waiting, \code{thread_info(job)[["host_calls"]]} counts handoffs to
the session thread. \code{promoted} is one if the job switched to the
session heap, and \code{exclusive} is one for either kind of pause.
Registered routines can opt into concurrent execution with
\code{R_ThreadSharedMethods_v1}, \code{R_ThreadSharedExternalMethods_v1}
or \code{R_ThreadSharedExternal2Methods_v1}. These tables specify the
calling convention, routine address, name and arity.

For an existing binary, \code{threads.native} can instead be a list of
individual registered \code{.Call} and \code{.External} routines from
\code{\link{getDLLRegisteredRoutines}}. R reads the option at submission.
Only include routines whose code and dependencies support simultaneous
calls from different threads. They must treat shared inputs as read-only.
The experimental setting \code{"concurrent"} extends this permission to
all registered routines using these interfaces. It can produce incorrect
answers or crash R if a library shares mutable C state or requires a
particular operating system thread. Raw addresses, \code{.C} and
\code{.Fortran} still use the session thread.

A concurrent native routine can call back into R on its worker.
If the callback suspends in \code{wait} or \code{wait_any}, the worker
can run another invocation of the same routine. The callback resumes
on its original operating system thread. Routines allowing such waits
must support reentry on that thread. Avoid holding a lock across a wait
if another invocation might need it. An interrupt check alone does
not switch evaluations while the native routine is active.

Ordinary errors and warnings run worker-local handlers. An uncaught
error runs exit actions and retains its message and classes at \code{wait}.
The message saved by \code{try} for \code{geterrmessage} stays with
the evaluation across a wait.
Unhandled warnings are delivered at the first session wait. Cancellation and
unsupported runtime operations terminate evaluation directly.
The worker can format numeric and complex values and deparse ordinary
expressions. It leaves messages untranslated by default. Calls to
\code{Sys.time()} read the wall clock. \code{proc.time()} reports
process-wide CPU usage and elapsed time since R started. While jobs are
active the character locale (\code{LC_CTYPE}) cannot change. Other
locale and ICU changes are coordinated with the session.
Indexing a compact range does not expand it in the session. An operation
requiring contiguous data can allocate a private buffer for the job.
The session defers automatic compilation of uncompiled closures while
jobs are outstanding. Existing compiled code can still run.

Before an unaudited native callback in the session, workers pause at
evaluator checkpoints. If the callback re-enters R and calls
\code{wait}, \code{wait_any} or \code{mtlapply}, workers run while
the session waits. They pause again before an interrupt handler runs
or the callback regains control. Otherwise, workers resume when the
outermost callback returns or unwinds. A long native call in the
session can delay progress.
During in-place replacement a coercion method or handler cannot
submit work or block on an unfinished job. Live custom connections and
custom-allocated vectors prevent submission. The pool cannot be reused
after a fork.
}
\section{Memory and collection}{
All interpreters use one heap. Each pool thread has its own allocation
area and normally collects its temporary objects independently. When a
worker returns an object or stores it in a shared binding, the object
joins the shared generations at its original address. The worker can
reuse other slots on the same page for later calls.

On a worker, \code{gc()} normally collects and reports that worker's
local area. After switching to the session allocator with exclusive
access, it runs a session collection. In the session, a young collection
can run while workers compute. A full \code{gc()} pauses active workers
and reports live cells across the heap, counting shared objects once.
The session's collection thresholds apply to its own allocations and
published objects. Local allocations have independent thresholds.
}
\section{Event loops}{
\code{thread_event_fd(future)} returns a borrowed integer file descriptor.
It becomes readable when the future succeeds, fails or is cancelled, even if
it finished before registration. Keep the future alive while watching the
descriptor. Do not read or close it. The descriptor stays readable until the
future is finalized. Without an argument, the descriptor signals pool
activity. The normal R input handler and \code{thread_poll} drain only the
pool descriptor.

Workers look up ordinary bindings directly, even while the session
runs other code. A session update can briefly delay a lookup.
Workers intern strings in the same table as the session. They still
need the session to resize that table, install new symbols, apply
shared writes and publish results.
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
A worker can call \code{events$pending()} to count distinct
futures in the set, including completed futures awaiting delivery.
Call \code{add} and \code{poll} in the session.
}
\value{
\code{background} and \code{then} return a \code{thread_future} external pointer.
\code{wait} returns the result with the expression's original visibility,
including on repeated waits, or signals a \code{thread_error}. Ordinary
list-based errors retain their original classes, call, message and fields
when they can be returned to the caller. Tracebacks are not collected.
Cancellation signals \code{thread_cancelled}. If a predecessor failed or
was cancelled, the dependent signals \code{thread_dependency_error}.
Both inherit from \code{thread_error}.
The first \code{wait} in the session signals that job's unhandled
warnings before returning the result or signaling an error. Subsequent
waits do not repeat them. Worker waits and continuations leave warnings
available to the session on each original future.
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
\code{thread_poll} services pending requests and returns \code{NULL}
invisibly. \code{thread_status} returns a status string.

\code{thread_info()} reports pool size, pending work and live task
records, including retained futures. While jobs are outstanding,
\code{young_collections} counts session collection passes that leave
workers running and \code{joint_collections} counts passes that trace
parked workers. Both counts are cumulative across jobs.
\code{worker_collections} counts local collections and \code{worker_pages}
counts newly allocated 8 KiB small-object pages, excluding reused pages.
\code{worker_vector_reuses} counts allocations served from the worker's
reserve of vector storage.
These totals include completed futures and \code{mtlapply} workers.
\code{table_updates} counts how often the session closes shared tables
to readers, including for writes, collection and result publication.
An update counts even if no reader had to wait.
\code{park_seconds} totals elapsed time waiting for readers to stop.
\code{gc_pause_seconds} and \code{native_pause_seconds} measure the
subsequent time parked for session collections and native calls.
A collection inside a native call counts towards that call once.
\code{thread_info(future)} reports the one-based worker index.
\code{waiting} is 1
while the job is suspended in \code{wait} or \code{wait_any}, including
while its worker runs a child. \code{lookups}
counts requests to resolve bindings in session environments. Local reads
require no such request. \code{peak_roots} counts the most
distinct session objects lent to a job between session collections,
excluding the initial call and permanently rooted environments.
\code{collections}
counts private garbage collections, excluding the final scan for surviving
objects. \code{bytecode} counts entries into the worker bytecode evaluator.
\code{native_calls} counts calls through the native interfaces.
\code{exclusive} is 1 if the job took exclusive access.
\code{host_calls} counts handoffs to the session thread.
\code{promoted} is 1 if the job switched to the session allocator and
retained exclusive access through the end of its invocation.
\code{thread_info()$exclusive_jobs} is the cumulative count of such
jobs, including map workers. A zero flag alone cannot establish that
two jobs ran simultaneously.
For a finished job, \code{requests} counts all shared operations,
including interning and ordinary reads handled by the worker.
\code{session_requests} counts the subset that needed the session thread.
With no future, \code{thread_info()} reports cumulative totals for both
counters across completed jobs, including \code{mtlapply} workers.
\code{timed_requests} counts requests timed by the worker's dispatcher.
The first request goes through the dispatcher. Subsequent direct
binding reads count as requests and skip the timer, including when
the worker can immediately regain read permission. A timed request
can finish entirely on the worker.
\code{first_request_seconds} measures the first timed request, if any.
\code{request_seconds} totals elapsed time for timed requests, including
scheduling delays. \code{collection_seconds} totals time in private
collections. These times for different jobs can overlap.
After a successful call, \code{adopted_pages} counts distinct pages on
which the job published small objects. \code{adopted_bytes} includes
these pages and separate allocations for large vectors, including their
headers. Two calls can publish objects on the same page, so adding these
figures can count a page more than once.

\code{peak_heap_bytes} estimates the job's peak local allocation from
its Ncells and Vcells in the same units as \code{gc()}. It includes
temporaries and excludes unused slots, borrowed objects, stacks,
collector metadata and native library allocations. Each worker can keep
up to 1 MiB of empty pages and a separate 1 MiB of reusable vector
storage between calls. The latter holds blocks of at least 8 KiB and
reuses a block only for a vector requiring the same number of bytes.
}
\examples{
\dontrun{
old <- options(threads = 2L)
set.seed(42)
mtlapply(1:4, function(i) mean(stats::rnorm(10000L)))

job <- background(sum(1:1000000))
average <- then(job, function(total) total / 1000000)
wait(average)

options(threads = 1L)
parent <- background({
    child <- background(sum, 1:10)
    wait(then(child, sqrt))
})
stopifnot(identical(wait(parent), sqrt(55)))

out <- new.env(parent = emptyenv())
job <- background({
    out$values <- list(x = 1:4, total = sum(1:4))
    NULL
})
wait(job)
out$values
options(old)
}
}
\keyword{programming}
