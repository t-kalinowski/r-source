# What changes if workers collect temporary objects earlier?

In the [five-worker profile](README.md), running five π jobs at once
cost more than the drop in clock speed could explain. The extra time
showed up in the vector arithmetic. We tested two changes to the initial
collection thresholds in disposable builds. All the measurements below
use the same assignments of seeds to inputs. The scheduler stayed dynamic.

## The cost of the temporary vectors

We put timers around three parts of the R function and checked its 60
estimates against the original. These are [median milliseconds](vectors.csv)
per fifth of the work. The single worker ran the whole loop and we divided
by five. The parallel columns average the time in each stage across five
workers. Each column covers 36 warmed maps in three sessions.

| Stage | One worker, divided by five | Five workers | Five, [earlier collection](vectors2.csv) |
| --- | ---: | ---: | ---: |
| Seed and draw two vectors | 23.64 | 25.44 | 25.46 |
| Compute `x*x + y*y` | 0.92 | 3.87 | 1.41 |
| Compare to 1 and take the mean | 1.27 | 1.43 | 1.38 |

The last column starts each worker's private heap with a vector
collection threshold of 2 MiB instead of 8 MiB. This changes when
temporary storage can be reused. The vectors and the operations on
them are unchanged. The arithmetic recovered about 2.46 ms. The time
spent drawing random numbers hardly moved.

As an independent check, we replaced the vector expression with a
single pass in a registered native routine built by stock R. The routine
counts qualifying points without allocating product, sum or comparison
vectors. With the original thresholds the map fell from 31.23 to
26.58 ms and produced identical results. The serial version also improved
by about 14%. This isolates the cost of the expression, including the
different implementation. It does not measure the cost of allocation alone.

## Two kinds of temporary storage

* **Vectors.** In a [sweep of six initial sizes](heap.csv), lowering
  the vector threshold from 8 MiB to 2 MiB changed the average peak private
  heap for π from 7.68 to 1.75 MiB per worker. Each worker collected about
  11 times instead of twice, spending a total of 0.015 ms in those
  collections. The **sum** of the individual peaks fell from about 38 to
  9 MiB. That figure includes objects beyond the live inputs and results.
  The peaks may occur at different times. We did not measure cache misses.
* **Small R objects.** With 2,000 short resamples each worker typically
  completes 400 calls. Reducing the vector threshold to 2 MiB alone
  triggered no collections. In a [separate test](nodes.csv), lowering
  the initial node threshold from 65,536 to 8,192 reduced peak private
  storage from 4.75 to 0.66 MiB per worker. About seven collections
  cost 0.055 ms in total per worker. The map fell from 9.54 to 9.02 ms.
  Keeping four times as many free pages between maps with the original
  node threshold saved less, about 0.18 ms.

The vector sweep used 36 paired rounds. The node sweep crossed four
thresholds with two reserve sizes and used 48 paired rounds. Each
experiment ran in three sessions, with the order rotated within a
session. Both thresholds can grow to accommodate the live data.

## Check with only the constants changed

First we [changed just the vector threshold](confirmation.csv).
The π map went from 31.14 to 28.59 ms. It improved in all 32 rounds.
The 2,000-resample case took 0.8% longer and 20,000 cheap increments
took 3.1% longer.

Then we [changed both initial thresholds](combined.csv) and repeated
the comparisons. The instructions in the two libraries' executable
sections matched byte for byte. Only three bytes differed in their
read-only data sections. Both builds used the same queue, dynamic index,
wakeups and collector. The change affects the initial private heap
for each runner and future. It leaves the session heap alone.

| Work | Original ms | Earlier collection ms | Original speedup | New speedup | Paired elapsed change |
| --- | ---: | ---: | ---: | ---: | ---: |
| Estimate π | 31.18 | 28.62 | 4.53× | 4.97× | −8.2% |
| Bootstrap 2,000 × 272 | 9.51 | 8.94 | 4.19× | 4.50× | −6.0% |
| Bootstrap 200 × 17,408 | 28.56 | 28.30 | 4.86× | 4.92× | −0.9% |
| Add an argument | 12.37 | 12.41 | 4.40× | 4.43× | +0.1% |
| Long calls first | 12.99 | 12.99 | 4.41× | 4.40× | +0.2% |
| 20,000 increments | 2.77 | 2.65 | 2.94× | 3.07× | −3.9% |

Each comparison used four pairs of fresh sessions with alternating
launch order and eight measured calls per session. The 2,000-resample
map was faster in 32 of 32 pairs and π in 31 of 32. Each speedup uses
the serial median from its own build. Paired changes are medians of
individual percentage changes. Small variations in the serial baseline
can move the speedup even when elapsed time barely changes.

The serial baseline varied between experiments. The original π function
took 128.71 ms in the stage experiment and 141.08 ms here, with median
minor page fault counts of 5,120 and 14,229 respectively.
Compare elapsed times within each experiment. A speedup close to 5×
against the session does not imply that each worker runs as fast as
it would on an otherwise idle CPU.

All 119 checks in `tests/native-thread/run.sh` passed in the build with
both thresholds changed on this Linux x86-64 host.

The evidence points to memory reuse as a practical way to improve these
examples. We could not separate cache misses from bandwidth or other
memory effects on this host. Large retained results or a different CPU
may favor different collection thresholds. These experiments left the
branch's runtime unchanged.
