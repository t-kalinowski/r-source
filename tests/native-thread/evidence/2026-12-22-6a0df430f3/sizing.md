# Choosing the local collection threshold

An allocation area should be large enough to build a result, but small
enough for short-lived allocations to fit in the pages a worker keeps
between calls. These objectives give different answers for a loop
creating temporary lists and a call returning one large list.

In the [sizing trials](sizing.csv) at five workers, 60 calls each built
16,384 temporary lists and returned a number. With the original 65,536
cell trigger and 1 MiB of reusable empty pages per worker, the next
batch requested 20,610 fresh pages even after warmup. Allocating and
releasing the same amount of storage on every call defeated the
purpose of keeping the allocation area alive.

| Starting cells | Empty pages per worker | Local GCs | Fresh pages | Batch ms | Process RSS MiB |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 65,536 | 1 MiB | 60 | 20,610 | 83.33 | 108.8 |
| 65,536 | 4 MiB | 60 | 0 | 77.95 | 107.8 |
| 8,192 | 1 MiB | 600 | 0 | 79.24 | 75.4 |

The smaller trigger and larger reserve both eliminated fresh pages in
this case. The smaller trigger used about 32 MiB less resident memory.
Frequent local collections here are cheap because the worker walks
the survivors. Nearly all the temporary lists are already dead.

For the second workload, ten calls each returned a list of 32,768
integers. With an initial trigger of 8,192 cells, doubling the surviving
count after each collection meant 30 local collections per batch. Giving
the next cycle at least 65,536 cells after a high-survival pass brought
this down to ten. In the second trial the latter policy took 5.60 ms.
Starting at 65,536 cells and keeping 4 MiB of empty pages took 4.11 ms.
The chosen policy favors a lower idle footprint. There is still a cost
for lists that survive almost intact.

## Method

These are exploratory measurements from one process per configuration,
width and workload. Each row in the table is the median of samples 1–5
in trial 2. Sample 0 includes starting the pool. RSS is read immediately
after the timed section and includes the whole process. Small timing
differences here are insufficient to rank configurations reliably.

Start at `8b5b8d6417`. In `src/main/memory.c`, set `h->nsize` at the
start of a job to `initial_nodes` and set `LIVE_IDLE_PAGES` to
`idle_kib * 1024 / LIVE_PAGE_SIZE`. Trial 1 kept the original growth
rule. Trial 2 used the larger of `growth_floor` and
`2 * R_NodesInUse + 1` after a collection with more than half the
initial cells still live. Rebuild `memory.o` and relink `libR.so` for
each configuration. Run [pages.R](pages.R) once per combination of
width 1 or 5 and workload `temporary` or `cells` on CPUs 0–5.

The [final policy](../../../../src/main/memory.c) starts at 8,192
cells and 1,048,576 vector cells (8 MiB here). It keeps up to 1 MiB
of wholly empty pages per worker. A mixed page with published results
stays in the shared heap until a full collection can redistribute its
slots. The thresholds control when to collect. They do not cap memory
use.
