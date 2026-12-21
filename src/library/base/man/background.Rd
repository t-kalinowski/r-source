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
Before processing any inputs, the calling session evaluates all supplied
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
submission. Use \code{file.path} to join path components. Only the
session can change the working directory.

\strong{Random numbers.}
For \code{sample}, \code{sample.int} and supported random draws such
as \code{runif} and \code{rnorm}, call \code{set.seed} in the job
first. Mersenne-Twister and L'Ecuyer-CMRG are available with the
default normal and sample kinds. The stream belongs to the invocation.
Workers cannot read the session's \code{.Random.seed} binding.
Each parallel call to \code{FUN} starts unseeded, including when a worker
handles several inputs. For a reproducible map, seed each call using the
input index.

\strong{Dependencies.}
\code{then} applies a closure or builtin to the predecessor's value
followed by its extra arguments. The caller evaluates these arguments
at submission. A continuation uses no worker until its predecessor
succeeds. A worker cannot submit another job.

Workers can inspect futures using \code{resolved} and \code{thread_status}.
They can use \code{wait} to read a published result, or wait for an
earlier running job or a result awaiting publication. Waiting occupies
one worker. A worker cannot wait for a queued job, itself, or a job
that started later. If all inputs to \code{wait_any} are unfinished,
at least one must be eligible for a wait. Any member can then finish
first. Selection leaves the value, warnings and errors for \code{wait}.

Cancellation is cooperative. A long primitive can delay it.
}
\section{Supported operations}{
Workers support a subset of base R. They can create private frames
and closures, use local active and delayed bindings, and call
\code{lapply}, \code{vapply}, \code{mapply} and \code{rapply}.
The runtime rejects access to shared active bindings, forcing
unevaluated shared user promises, writes through a user database,
and arbitrary native callbacks. Supported shared ALTREP objects include
base compact sequences, deferred numeric strings and base attribute
wrappers over supported storage.

Load packages in the session before using them in a worker.
The session can fetch lazy exports and their private helpers from loaded
namespaces. Supported \pkg{stats} operations include linear models,
binomial and Poisson regression, optimization and numerical integration.
R callbacks run on the worker performing the computation.

A registered \code{.Call} routine may opt into concurrent use of the
loaded DLL through \code{R_ThreadSharedMethods_v1}. The corresponding
tables for \code{.External} and \code{.External2} are
\code{R_ThreadSharedExternalMethods_v1} and
\code{R_ThreadSharedExternal2Methods_v1}. The session checks the routine
and argument count and prevents unloading until publication.

Ordinary errors and warnings run worker-local handlers. An uncaught
error runs exit actions and retains its message and classes at \code{wait}.
Unhandled warnings are delivered at the first session wait. Cancellation and
unsupported runtime operations terminate evaluation directly.
The worker can format numeric and complex values and deparse ordinary
expressions. It leaves messages untranslated by default. Calls to
\code{Sys.time()} read the wall clock. \code{proc.time()} reports
process-wide CPU usage and elapsed time since R started. Calendar
conversions that can change the time zone remain on the caller.
Calls to \code{gc()} collect the invocation's private heap and report its usage.
Both values of \code{full} collect its single generation. Verbose output
is unsupported. GC torture settings also belong to one invocation.
While jobs are active, the session cannot change the locale or
reconfigure its ICU collator.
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
\code{thread_poll} services pending requests and returns \code{NULL}
invisibly. \code{thread_status} returns a status string.

\code{thread_info()} reports pool size, pending work and live task
records, including retained futures. While jobs are outstanding,
\code{young_collections} counts session collection passes that leave
workers running and \code{joint_collections} counts passes that trace
parked workers. Both counts are cumulative across jobs.
\code{table_updates} counts how often the session closes shared tables
to readers, including for writes, collection and result publication.
An update counts even if no reader had to wait.
\code{park_seconds} totals elapsed time waiting for readers to stop.
\code{gc_pause_seconds} and \code{native_pause_seconds} measure the
subsequent time parked for session collections and native calls.
A collection inside a native call counts towards that call once.
\code{thread_info(future)} reports the one-based worker index.
\code{waiting} is 1
while the worker is suspended in \code{wait} or \code{wait_any}. \code{lookups}
counts requests to resolve bindings in session environments. Local reads
require no such request. \code{peak_roots} counts the most
distinct session objects lent to a job between session collections,
excluding the initial call and permanently rooted environments.
\code{collections}
counts private garbage collections, excluding the final scan for surviving
objects. \code{bytecode} counts entries into the worker bytecode evaluator.
\code{native_calls} counts direct native calls authorized by the session.
For a finished job, \code{requests} counts all shared operations,
including interning and ordinary reads handled by the worker.
\code{session_requests} counts the subset that needed the session thread.
With no future, \code{thread_info()} reports cumulative totals for both
counters across completed jobs, including \code{mtlapply} workers.
\code{first_request_seconds} measures the first request, if any.
\code{request_seconds} totals elapsed time for all requests, including
scheduling delays. \code{collection_seconds} totals time in private
collections. These times for different jobs can overlap.
After a successful call, \code{adopted_pages} counts small-object pages
retained by the session and \code{adopted_bytes} includes these pages and
the separate allocations for large vectors, including their headers.
For a finished call, \code{peak_heap_bytes} measures the maximum
private heap size in the same units, including temporary objects. It
excludes stacks, collector metadata and native library allocations.
Each worker can keep up to 1 MiB of empty pages for reuse. These pages
count toward a job's private heap only when it uses them. Borrowed
objects contribute zero bytes.
}
\examples{
\dontrun{
old <- options(threads = 2L)
mtlapply(1:4, function(i) {
    set.seed(i)
    mean(stats::rnorm(10000L))
})

job <- background(sum(1:1000000))
average <- then(job, function(total) total / 1000000)
wait(average)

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
