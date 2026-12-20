# Timing the homepage examples

These are local measurements of runtime `0ba22a93c0` on Ubuntu 24.04 x86-64.
The CPU was an Intel Core i7-8700K with six physical cores and two hardware
threads per core. The OS could place the session and workers on logical
CPUs 0 through 5, one per physical core. No worker was pinned individually.

Each table shows the median of 15 observations from three R sessions.
Each observation includes submission, scheduling, evaluation and collection.
The scripts warm up each case and compare every timed result with `lapply()`.
A zero in the threads column denotes `lapply()` in the same executable.
With one thread, `mtlapply()` uses the session and futures use one worker.

- `run*.csv` covers the six workloads and two ways to estimate π.
- `stock*.csv` uses the same functions with stock R 4.6.2. The two builds
  can differ in compiler and library settings. Use the within-build
  comparison to isolate the effect of changing the number of workers.
- `scaling*.csv` varies both the number and size of the bootstrap samples.
  The even run measures thread counts in reverse order.

## Reproduce

Run from the source directory. Set `candidate` and `stock` to the two
Rscript executables. Adjust the CPU set for the topology of the test host.

```sh
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
script=doc/native-threads-site/compare.R
for i in 1 2 3
do
    taskset -c 0-5 "$candidate" --vanilla "$script" "run$i.csv"
    taskset -c 0-5 "$candidate" --vanilla tests/native-thread/bootstrap-scaling.R "$i" "scaling$i.csv"
    taskset -c 0-5 "$stock" --vanilla "$script" --stock "stock$i.csv"
done
```

## What changed

Every worker requests one input at a time from the same queue.
The uneven example puts the 60 long calls first, followed by 1,140 short
calls. This gives all workers a chance to run the expensive calls.

For the small bootstrap, each worker looks up `minutes` and dispatches
`mean()` for each input. With the session waiting and functions already
loaded, these operations need no session requests. They still cost work
in the worker. Larger samples spend more of their time drawing values.

## Futures and the foreground session

The simulation submits 60 futures and collects them in input order.
A future has its own expression, completion, and result. The map shares
that setup across calls on a worker. Calling `wait()` lets workers read
ordinary bindings directly while the session waits. Repeatedly testing
`resolved()` keeps the session running and can introduce extra requests.
