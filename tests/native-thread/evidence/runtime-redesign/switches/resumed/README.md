# Continuing a map after a shared argument becomes ready

A callback can request an argument the caller has yet to evaluate.
The worker can park that callback and take another input. When the
argument becomes ready, several callbacks can resume on the same worker. They
all have to finish. Previously their runners could keep taking turns
for the rest of the map, even after the callbacks had returned.

The worker now remembers one runner it parked **between inputs**. A
second runner on that worker can finish instead of taking another turn
if it has stored its result and that same map already has a runner
parked between inputs. The worker clears the saved pointer when it
dequeues the runner. The scheduler checks the pointer under the lock
it already takes to yield. There is no queue search. If a different
map owns that turn, the ordinary scheduling rules still apply.

The [progress test](../../../../live-map.R) leaves one worker available.
Input 1 asks for an argument, resumes, then waits for the last input.
The worker must let another runner claim that input. A stack parked
inside the callback at input 1 cannot do it. The test repeats with two
readers of the argument, so two callbacks can finish while the first
is still polling. Only one runner needs to keep taking inputs. Both
cases check that the caller evaluates the argument once and that every
answer arrives in order.

## Lookup table

The [lookup workload](lookup.R) fills 256 missing IDs in 262,144 rows.
The caller builds a list of 524,288 entries when a callback first needs
it (**Lazy**) or before timing starts (**Ready**). The Ready case still
passes the name of the prebuilt list as a lazy argument. Neither case
uses a synchronization gate or requests a collection inside the map.

Each row gives the median wall time in milliseconds and the median
paired ratio of new time to control time. MAD is the unscaled median
absolute deviation of the ratios. Lower counts pairs with a shorter
map time. CPU uses total process CPU time in the same intervals.

| Mode | Workers | Control | New | Ratio ± MAD | Lower | CPU ratio |
|---|---:|---:|---:|---:|---:|---:|
| Lazy | 2 | 899.70 | 190.25 | 0.212 ± 0.002 | 6/6 | 0.175 |
| Lazy | 5 | 365.48 | 126.92 | 0.346 ± 0.006 | 6/6 | 0.268 |
| Ready | 2 | 203.59 | 138.83 | 0.691 ± 0.025 | 6/6 | 0.532 |
| Ready | 5 | 69.14 | 63.16 | 0.904 ± 0.033 | 5/6 | 0.813 |

Lazy loading itself took 76.16 and 74.63 ms at two workers, and 87.30
and 87.52 ms at five. Live task counts sampled just before the loader
returned had medians of 43 and 42 at two workers, and 107.5 and 99.5 at
five. These counts include tasks in other states besides waiting. The
change leaves the initial demand for stacks in place. It takes effect
as resumed callbacks finish.

## Repeated increments

The [second workload](sustained.R) gives ten readers the same argument.
No other jobs are live. The caller holds the argument until
`thread_info()$live_tasks` reaches ten plus the worker count. The next
inputs wait for the caller to open a gate. At this point no callback
has finished and all ten readers have released their slots. Each
process measures twelve maps with this gate, dropping each answer or
keeping all twelve. The times include the wait at the gate.

We averaged elapsed and process CPU time per map across twelve calls
in each process. The new loop took less time in all 48 pairs. Median
CPU ratios ranged from 0.127 to 0.168 across cases. The table gives
elapsed time in milliseconds.

| Inputs | Workers | Mode | Control | New | Ratio ± MAD | Lower | CPU ratio |
|---:|---:|---|---:|---:|---:|---:|---:|
| 16,384 | 2 | Drop | 59.05 | 8.88 | 0.149 ± 0.003 | 6/6 | 0.127 |
| 16,384 | 2 | Keep | 60.27 | 9.52 | 0.160 ± 0.003 | 6/6 | 0.133 |
| 16,384 | 5 | Drop | 26.70 | 4.09 | 0.154 ± 0.004 | 6/6 | 0.155 |
| 16,384 | 5 | Keep | 27.54 | 4.28 | 0.155 ± 0.006 | 6/6 | 0.155 |
| 32,768 | 2 | Drop | 115.76 | 18.25 | 0.156 ± 0.006 | 6/6 | 0.132 |
| 32,768 | 2 | Keep | 121.80 | 21.88 | 0.181 ± 0.005 | 6/6 | 0.142 |
| 32,768 | 5 | Drop | 52.46 | 8.73 | 0.168 ± 0.004 | 6/6 | 0.157 |
| 32,768 | 5 | Keep | 58.04 | 11.70 | 0.204 ± 0.004 | 6/6 | 0.168 |

## Memory costs

The new loop allocated more worker pages in 35 of 48 pairs. At five
workers with 16,384 inputs it allocated fewer in every pair. The first
two measurement columns show median new pages per map. A page holds
small objects and is aligned to 8 KiB. Reused pages do not count.

The last three columns give the median paired change in process RSS
in MiB. We sampled after the twelfth map, after a full GC with the
chosen retention policy, and after dropping all lists and collecting
again. Checks and measurement records affect the process size.

| Inputs | Workers | Mode | Pages, control | Pages, new | End | After GC | After release |
|---:|---:|---|---:|---:|---:|---:|---:|
| 16,384 | 2 | Drop | 282.2 | 405.9 | +12.16 | +5.17 | +5.17 |
| 16,384 | 2 | Keep | 284.3 | 387.5 | +10.64 | +10.64 | +10.64 |
| 16,384 | 5 | Drop | 253.4 | 198.0 | −4.92 | −4.92 | −4.92 |
| 16,384 | 5 | Keep | 303.7 | 217.9 | −8.09 | −8.09 | −8.09 |
| 32,768 | 2 | Drop | 230.1 | 504.1 | +26.04 | +22.76 | +22.76 |
| 32,768 | 2 | Keep | 396.9 | 560.7 | +9.07 | +9.07 | +9.07 |
| 32,768 | 5 | Drop | 255.3 | 495.7 | +21.82 | +18.30 | +18.30 |
| 32,768 | 5 | Keep | 414.0 | 762.1 | +20.36 | +20.36 | +20.36 |

RSS after release rose in 32 of 48 pairs. Live Ncells and Vcells
matched exactly between builds in all 48 pairs at both full collections.
The system allocator can retain memory even after R frees objects.

One possible contributor is the number of answers held by a single
runner. Each runner starts with a collection threshold of 8,192 nodes.
If more than half survive a local collection, R raises the threshold
to at least 65,536. Concentrating answers on fewer runners can take
a runner past that threshold. With 32,768 inputs and two workers in
Drop mode the median worker collection count fell from 47.46 to 20
per map while the new page count more than doubled. The counters do
not identify the cause of individual allocations.

## Reproduction

Use Linux [shared builds](../../../../README.md#build-and-run) of
`1a548bd796` and `2852f8aea1`. The control has the same runtime source
as `068785bb5a`. We used GCC 13.3, `-g -O2`, reference BLAS and six
physical cores on a Core i7-8700K. The probes check the loaded library
using `/proc/self/maps`. Set `build` to an absolute build directory.
Run in this directory.

```sh
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
export EXPECTED_LIBR="$build/lib/libR.so"
taskset -c 0-5 "$build/bin/Rscript" --vanilla lookup.R "$width" "$mode"
taskset -c 0-5 "$build/bin/Rscript" --vanilla sustained.R "$width" "$size" "$retention"
```

Run the two series separately. For lookup, vary width (2, 5), mode
(`lazy`, `ready`) and build (control, new) in that order with build
varying fastest. For increments, vary width (2, 5), size (16384,
32768), retention (`drop`, `keep`) and build (control, new). Each
command starts a fresh process. Run six rounds, reversing the entire
order in even rounds. Both scripts check the answers and caller RNG
state outside the timed intervals.

[Times](times.csv) gives ratios by launch order. The control runs first
in odd rounds. [Resources](resources.csv) gives medians for the public
counters, loader and memory snapshots. Each paired change subtracts
the control value from the new value. `joint` counts visits to worker
roots. A single pause can include several visits. `worker_gc` counts
collections requested by workers. The aggregate API reports no total
for time in private collections.
