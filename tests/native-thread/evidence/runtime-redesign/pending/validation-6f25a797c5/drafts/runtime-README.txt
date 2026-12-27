# Threaded runtime results

The frozen runtime at `6f25a797c5` runs parallel `mtlapply()` calls from a shared map descriptor.
The session coordinates the call and handles requests. Workers claim
input positions with the shared counter and write each answer once into
the hidden result list. A call that waits keeps its stacks and releases
its execution slot. It resumes on the worker that started it.

The final combined benchmark campaign is pending. The earlier literal-call
study at `edd2341600` still took longer than `lapply()` for two inputs.
Its figures and the isolated studies below describe their recorded
revisions. They do not establish a general speedup for this source.

The fresh GCC 13, GCC 14, ASan and UBSan builds have each passed the public
137-check suite. The new Ubuntu installer has also recorded 137 passing
checks, and its 200-package comparison matched all 2,218 answers in
1,548 fresh processes. TSan, strict-barrier and remaining package
checks are still in progress. See [validation](validation.md) for the
current status and scope.

## Studies and checks

- [Elapsed time, CPU, GC and memory by workload](measurements/README.md)
- [Evaluating the literal two-input expression](dispatch/literal/README.md)
- [Time inside a map and overlap between inputs](dispatch/README.md)
- [Time available for overlap in a serial call](dispatch/serial/README.md)
- [Selecting primitive implementations at pool startup](dispatch/startup/README.md)
- [Reading thread settings at submission](dispatch/options/README.md)
- [Initializing a runner under the pool mutex](dispatch/admission/README.md)
- [Checking whether a child inherited the pool](dispatch/process/README.md)
- [Cost of switching between evaluations](switches/README.md)
- [Consecutive jobs on one worker stack](switches/consecutive/README.md)
- [Resuming several inputs after a shared argument is ready](switches/resumed/README.md)
- [Dispatch, collection, allocation retirement and direct writes](stages/README.md)
- [Future waits and shared writes](handoffs/README.md)
- [Skipping an empty publication queue](handoffs/empty/README.md)
- [Sending assignments to the session](shared-writes/README.md)
- [Waiting for readers to finish a lookup](shared-writes/writer-poll/README.md)
- [Notifying the session about shared writes](shared-writes/signals.md)
- [Waking workers, publishing results and starting a pool](shared-writes/progress/README.md)
- [Polling with one or six CPUs](polling/README.md)
- [CPU time after a burst of calls](polling/idle/README.md)
- [Loop and argument allocation costs](evaluator/README.md)
- [Compact sequence dispatch](evaluator/altrep/README.md)
- [Ownership checks during allocation, lookup and mutation](ownership/README.md)
- [Worker page allocation and reclamation](heap-pages/README.md)
- [One worker and 1,000 queued parents](heap-pages/parents/README.md)
- [Reusing stacks between consecutive waits](heap-pages/parents/reuse/README.md)
- [Checks on Linux, the Ubuntu installer and 200 packages](validation.md)

## What changed since `a10bc7ef5e`

A pool width change applies to work already waiting. When a parent
waits for a queued child, the child gets the next available slot
ahead of a sibling that just yielded. This preference survives
a width reduction and a collection during the handoff. If a caller
stops waiting, its child no longer takes priority over another
caller's outstanding request. Workers allocate their stacks on first
use and can reuse a runner between maps. Since `e63ea09471` a busy worker
can keep two completed sets of stacks for the next parent and child.
It releases the spare before sleeping. In the paired comparison with
`edd2341600`, 1,000 queued parents took 22% less time to finish at width
one. Submitting those parents one at a time took 44% less time.

At `068785bb5a`, a worker hands off a completed call and can start
the next job with a fresh interpreter on the same stack. In a trace of
24,576 two-input maps the workers started 40,232 runners with 2,259
trips to and from an evaluation stack. All 24,576 waits in a separate
test still parked and resumed. Compared with `1903b73df4`, continuous
two-input maps at width two took 15–16% less time in six paired runs.
Some first calls and maps of 200 increments took longer.

Several callbacks can park on the same worker while the caller
evaluates one argument. At `2852f8aea1`, once those callbacks have
finished, one runner can continue taking inputs on that worker.
The others can finish without taking another turn. An input still
waiting inside its callback always keeps its own stack. In
[repeated maps with ten readers](switches/resumed/README.md), median
elapsed time fell 80–85% relative to `1a548bd796`. Resident memory
after releasing results and collecting was higher in 32 of 48 pairs.

Growing a private allocation area in smaller steps saved 7–21 MiB
after releasing the 32,768-input maps. On the largest ordinary
maps that kept their results it raised peak resident memory in
all twelve pairs. The median increases were 26 MiB at width two
and 40 MiB at width five. We kept the previous growth rule.
The measurements archive includes the `area-growth` trial.

We kept the existing code for initializing a runner. Copying a
prepared task saved 19–29 ns per runner in isolation, but had little
effect on continuous two-input maps with this scheduler. At width five
it slowed maps of 200 increments in six of eight pairs, both when
keeping results and when dropping them.

Building the loop's three argument bindings together saved 59–69 ns
per runner in two-input maps. The two-worker loop keeping all
answers took 3.5% less time, but the same loop at width five took
2.7% more time. Both widths took longer when keeping just the last
answer. The `frame` comparison in the measurements archive includes
the whole calls and a separate trace of each step. We kept the
existing argument matching code.

We also tried releasing a successful runner without taking the pool
lock a second time. This helped continuous runs of 200 increments at
width five but did not consistently help individual calls or two-input
maps. The measurements archive includes both trials in `admission` and
`retirement`.

The worker keeps one set of stacks when idle. After 1,024 nested
waits, that set had 40 KiB resident. A separate experiment touched
about 8 MiB of native stack in one of three nested calls. The worker
at `068785bb5a` kept the outer call's stack. The previous build kept
the middle call's stack. In both cases, if the deep call ran on the
retained stack those pages stayed resident through a collection and
one more call.

The session and workers poll briefly for short exchanges. Multiple pending
notifications can share one byte on the session's descriptor.
The pool mutex orders status changes. Atomic release stores update
flags for job requests, wakeups and publication. A poller rechecks
the flag under the mutex. The separate checks that prevent a read
from overlapping a write still use sequential consistency.

When closing the binding tables, a writer can now poll an active
reader for about four microseconds before sleeping. In the lighter
of two fixed-window trials, five continuous readers saw about the
same lookup rate as with immediate waits. The writer took 12% less
time per assignment in a burst. With more contention for CPU time,
writers gained more and reader throughput fell. The one-CPU runs
showed no reliable improvement in the longest delays.

Workers tell the session about a new request and wake it before
parking. Grouping the two flags in `1903b73df4` cut time per map of
4,096 scalar assignments by 9–11% in the two-worker loops. The change
had less effect with five workers. The placement study found other
arrangements with similar gains. Some future timings were slower.

We kept both stores that tell workers when the session is waiting.
Using relaxed stores reduced time in two-worker scalar write loops
that dropped results in 12 of 14 pairs. A serial control also
improved in 12 pairs, although it never used the changed code.
Warm two-input calls at width two took longer in 12 pairs.
The `reader` study in the measurements archive includes both runs.

At `b6282b98c7` the session skips an extra process check and lock
when there are no replies, results, finalizers or GC requests to
handle. Relative to `1370f9facd`, median paired time for repeated
`wait()` calls on a completed future fell by 36%. Continuous
submit-and-wait times fell by 9–12% at widths one, two and five.
The first call after idle took longer at widths one and two.

Since `2f092a7fe4`, the session remembers where to find the width,
native access policy and RNG policy in the options list. It drops
those references when an option changes or a collection starts.
With the default options, continuous submit-and-wait times at width
two fell by about 5% in a separate comparison with `1370f9facd`.
Two-input map timings were mixed. Both operations benefited more
when we added hundreds of unused options.

Since `a2e6be51bf`, a handler in the child marks any pool inherited
through `fork()`. In [eight paired rounds](dispatch/process/README.md)
with `068785bb5a`, checking that marker instead of calling `getpid()`
cut elapsed time by 11–15% on continuous two-input maps at width
two. A batch of 128 futures took 26–36% less time across the tested
widths and phases. Individual calls varied. The warm time for a
single future at width two rose 19%. Serial arithmetic took 8–11%
longer in a second series. A build that registered the handler
but kept the process checks also showed that slowdown.

A child created by `parallel::mcparallel()` can start a pool if the
parent has never started one. Otherwise the child drops the parent's
job count and detaches the notification pipe when the native fork
call returns. It keeps worker allocations already visible to R, such
as strings. Collecting an inherited future closes the child's own
event descriptor. The parent can still wait on its original future.

Since `5cc107b261`, starting the pool also cleans up after an error in
event registration. The pipe stays local until both registrations
succeed. An R unwind removes any handler and closes both ends. In the
[public failure and retry check](dispatch/startup/failure.R), each of
two failed starts previously left another two pipe ends open. The
corrected code leaves no pipe ends and can start a pool after the file
connections are closed. This check requires a descriptor limit above
1,030, so it is separate from the ordinary suite.

The session builds a temporary index of the primitives that can run
concurrently. It consults that index once per primitive while starting
the pool and still checks each operation code. On this 64-bit build the
index uses 4,408 bytes of stack space during setup. The new lookup
reduced the median paired time for a first two-input map by 13.5% at
two workers and 4.6% at five relative to `2e337d189e`. The five-worker
result varied more. There was no clear change on later calls.

Printing, path and error buffers now live with the evaluation stacks.
This reduced the static thread-local storage in the Linux shared
library from 31,648 to 144 bytes. Ark could then load the library with
the default dynamic loader settings.

The caller evaluates supplied arguments when requested. A child future
or another input can be the first reader through a shared frame.
Nested waits, host callbacks and promoted jobs use the supplying
caller's stream. Each nonempty map still reserves six caller draws
in automatic mode. R computes the stream jumps on first use. An
inherited assignment to the global `.Random.seed` switches the
requesting evaluation to the session generator. A local binding
of the same name leaves the worker's stream alone.

While one evaluation is forcing a supplied argument, another
evaluation can still use `missing()` to tell whether it was supplied.
The check follows forwarded names without marking shared promises.
When two workers assign to different bindings in a shared S4
environment, each assignment leaves the environment's S4 flag alone.
Workers send operations that require the session directly to its
queue, even while another writer has paused reads.

The standard Unix console keeps the pool running while it asks
whether to save the workspace and runs `.Last()`. Cancelling an exit
at the prompt leaves pending jobs intact. During an operation with
pending cleanup, `.Last()` can see the caller's frames and condition
handlers. If it raises an error, R can release an interrupted map or
resume readers after a native callback or an in-place change.
If the caller exits while providing an argument, the session cancels
outstanding requests, including those already being processed.
A worker whose interpreter was lent to a native callback restores its
own stack bounds, pending promises and error target before unwinding.

The ordinary evaluator also changed. For example, formatting an
unused argument forwarded through `...` now follows the promises to
the original expression without evaluating it. This affects serial
calls too. Worker handlers can inspect the error and its call.
[The public tests](../../live-matching.R) exercise both paths.
The evaluator also uses fewer list cells for promised arguments and
reads compact loop bounds directly in compiled code.

The apply loop sets each index before it shares the binding. A callback
that replaces the internal `i` in `lapply()`'s frame can observe the
change. An active setter sees the next index when the loop needs it,
and a replacement made on the last iteration can remain in a captured
frame. The value of that internal binding is unspecified.

Worker pages retain their 8 KiB alignment while reserving only the
space needed for metadata and nodes. A full collection can release
excess empty pages directly. One `gc()` report covers the session,
active workers and parked calls. When a worker requests `gc()`,
the session replies before running pending finalizers. A finalizer
can then wait for a job that needs the worker's slot or a session
reply.

Session heap limits now apply when the session accepts a completed
answer or a shared write. An oversized result used to raise an error
at collection while leaving a successful future. A later wait could
still return it. At a limit the collector visits pending answers
after ordinary roots and charges each answer for the extra live
objects it retains. A failed future stays failed. A rejected shared
assignment leaves the previous binding intact. An operation that
switches to the session heap needs enough space for the worker's
whole live frame. The worker can catch that error and try again after
releasing private objects.

With default limits, adding the limit checks in the series ending at
`74569b84f9` raised the time of continuous two-input maps by 5–9% at
width two. A trial reusing fields in the map's queue entry restored
the previous descriptor sizes. It helped sustained two-input maps at
width five, but shared writes at that width took 2–5% longer and
submit-and-wait loops took 1–2% longer. We kept the separate fields.
See the `limits` and `compact` comparisons under `operations` in the
measurements archive.

Workers still collect private temporaries locally.
In [the collector study](stages/README.md#why-automatic-private-collection-remains),
all three joint collection budgets took longer for temporary lists.

## Experiments kept outside the runtime

The [saved trial data](pending/trials/README.md) include paired observations,
source and library identities, patches and portable summary checks.
Three changes remain unmerged.

- The CPU-affinity selector uses an ordinary mutex and skips polling
  when workers initially share one allowed CPU. It helped that series
  and continuous six-CPU maps and writes. Single warm future calls on
  six CPUs took about 12% longer at width two and 19% longer at width
  five. Its effect on the combined source still needs review.
- Grouping promise completion under one reader announcement helped
  forced calls with concurrent readers. Compiled arithmetic took
  roughly 12–19% longer in the ordinary comparison. We kept the
  existing completion code.
- The interpreted scalar extraction trial helped distinct-result
  maps. Two-worker identity maps retaining their answers took 3.2%
  longer and the five-worker arithmetic keep loop took 4.7% longer.
  An independent comparison on the combined source remains pending.
  Custom ALTREP methods can be called fewer times in that trial.

## Limits

These checks and measurements cover Linux x86-64 with glibc. Other
platforms remain unverified.

A parked call retains its native, bytecode and protection stacks.
One worker may have several ready calls pinned to it while another
worker is idle. Circular waits can require cancellation. Independently
retained children can continue after their parent is cancelled.
Code holding exclusive access can only wait for completed results.
It can ask the session to evaluate a supplied argument. It cannot
start an argument on a different worker while that worker is paused.

Warnings and messages from supplied expressions in a parallel map
normally use the caller's handlers. When a host callback or a worker
with exclusive access requests the argument, install warning or message
handlers inside the expression. A handler in `FUN` can catch an error
from a supplied argument. Distinct expressions can run in either order.
Duplicate readers can share an outstanding force through `...`,
positions such as `..2` and chains of local names.
The runtime does not analyze dependencies inside arbitrary expressions.
See [the runtime guide](../../../../doc/native-threads.md) and
[the function reference](../../../../src/library/base/man/background.Rd).

## Earlier measurements

The following files predate this comparison.

- [paired-maps.csv](paired-maps.csv) compares stock R, `e898f6b99e` and
  `c459cdf55a` in two rounds at widths 0, 1, 2 and 5.
- [staged-maps.csv](staged-maps.csv) covers intermediate collector,
  retirement, direct-write and lazy-argument builds in three short rounds.
- [ownership-experiments.csv](ownership-experiments.csv) covers page and
  binding-cache trials in four short rounds. The selection kept page
  reservation and ownership checks at cache fill.
- [parked-evaluations.csv](parked-evaluations.csv) predates the worker
  page packing and pressure fixes. Final parked-call and nested-wait
  measurements on the frozen runtime remain pending.
