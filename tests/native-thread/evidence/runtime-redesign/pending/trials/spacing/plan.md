# Can ordinary work between maps explain the warm timings?

The earlier six-CPU comparison at `068785bb5a` measured two calls to
`identity` per map with five workers. The median paired warm ratio for
Both over Control was 1.81. The four session medians for Both were
25, 66, 63 and 67 µs. Control took 26, 39, 32 and 35 µs. Both ran the
continuous loops 13–14% faster. Skip, which still polled on six CPUs
and used the ordinary mutex, also had a warm ratio of 2.03. These
results leave the cause of the warm difference open.

## Comparison

Use the Control and Selector overlays built from `068785bb5a` in the
single-CPU experiment. Only threads.o changes. Control uses the
ordinary pool mutex and the current adaptive polling window. Selector
chooses a mutex before starting the first worker. With CPUs 0–5
available, it uses the adaptive mutex and keeps the same polling
window. Its one-CPU path is inactive here. Selector and Both therefore
make similar choices on six CPUs, though the machine code differs.
Measure Selector directly. This comparison alone cannot attribute a
difference to either polling or mutex behavior.

Run the [paired harness](README.md) in fresh processes. Each round
has both builds at widths two and five. Reverse the complete order
in even rounds. With six rounds this gives 24 launches. In each,
measure two workloads, two identities and 200 increments. Each gets
21 repetitions of seven gaps, with the first gap rotating three
times through the list. Expect 294 rows per process, 7,056 raw rows
and 280 summaries. A smoke run has one round and one repetition,
giving 56 raw rows. Use it only to check execution and the export.

## What to compare

Use the time of the second map as the primary measure. Examine
paired ratios, absolute differences and how many rounds favor
Selector. The first map follows an idle period, as each sample ends
with two quiet intervals. Compare the actual gap lengths. The
difference between `timers` and `benchmark` includes thread_info(),
which allocates a result and takes the pool mutex. Compare both to
`direct` and to the ordinary reductions with nearby measured gaps.
These separate the effect of observing the pool from simply spending
time on the session thread.

Inspect total process CPU through both quiet intervals alongside CPU
in each interval and on the session thread. Delayed accounting can
move CPU across the map boundary. A faster second map can also cost
more CPU after the session finishes. Retain every observation.

Consider a bounded change to the idle poll window only if the
difference recurs in ordinary work and the gap measurements suggest
a transition near the current window. Check both widths and workloads
before interpreting a shift. A change confined to the benchmark
gap, inconsistent paired results or higher CPU use with no sustained
benefit would argue for retaining the current window. In a follow-up,
hold the mutex and the waits for requests and table updates fixed.
Compare the proposed change against Selector and recheck the existing
continuous workloads before drawing conclusions.
