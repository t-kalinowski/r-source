# Initializing a map runner

We kept the existing initializer. Two ways of reducing the work under
the pool mutex saved nanoseconds per runner. Neither consistently
improved both individual and continuous calls with the new scheduler.

The [earlier trace](../identity-intervals.csv) measured 0.69–2.10 µs
from input claim to release of the pool mutex for the last runner to
hand off on a two-input map. We isolated one part of that interval.
With GCC 13.3 and `-g -O2`, initializing the task copied a 656-byte
job to a temporary, cleared 872 bytes, then copied the job again.

| Trial on `1903b73df4` | Repeated operations | Median time saved per runner | Lower |
|---|---|---:|---:|
| Split assignment | Clear the task, copy the job | 1–16.5 ns | 83/96 |
| Copy the map entry | Copy the 872-byte task | 19–29.25 ns | 96/96 |

We compiled all three initializers into one object and linked it
three ways. Each selected body started at offset `0x5d5000`. The
ordinary `.text` bytes and writable symbol offsets matched. Each process
provided a median for the first claim and the later claims in each
continuous phase. The table gives the range of median paired savings
over workloads, widths, phases and claim groups. The counts share
processes. A separate build and repeat gave 1.75–19 ns and 14–29 ns.

## Whole calls

On `1903b73df4`, copying the entry saved 0.35–0.77 µs per continuous
two-input map in the median of six ordinary pairs. That change is
larger than the initialization savings alone. Both trials also let
GCC inline admission into the worker loop.

Eight rounds then compared [the two schedulers](../../switches/consecutive/)
with and without the entry change. The probe timed the full parsed
expression. Each pair gives median elapsed ratios for drop and keep,
retaining the last answer or all answers.

| Workload | Width | Chaining / original | Adding the entry copy to chaining |
|---|---:|---:|---:|
| Two identities | 2 | 0.862 / 0.836 | 0.995 / 1.003 |
| Two identities | 5 | 0.846 / 0.856 | 0.997 / 1.014 |
| 200 increments | 2 | 1.007 / 1.003 | 0.978 / 0.983 |
| 200 increments | 5 | 0.960 / 0.982 | 1.036 / 1.072 |
| One future | 2 | 0.846 / 0.846 | 1.028 / 1.025 |
| One future | 5 | 0.851 / 0.869 | 0.963 / 0.987 |

At width two, the first future with chaining alone gave 0.965 ± 0.080
using the unscaled median absolute deviation, lower in five of eight
pairs. Adding the entry copy to chaining changed continuous identity
times by less than 1.5%. At width five it slowed 200 increments in six
of eight pairs in each phase.

Six more rounds on `068785bb5a` compared the original initializer,
split assignment and a version that initialized the task fields for
maps and futures together before copying the entry. At width five,
the latter two took 31.7% and 37.0% longer for a single warm identity
call in the median pair. Split saved 3.8% and 2.5% on the continuous
identity loops but lost all twelve 200-increment comparisons, with
ratios of 1.025 and 1.072. Shared initialization gave 1.000 and 1.029
for those increments.

Copying an entry requires clearing its queue links. The
[successor check](successor.R) holds one worker busy while the first
map input queues a future and parks. The other worker must finish
the remaining inputs before running that future. Polling avoids
promoting it ahead of the map.

## Reproduction

Use Linux x86-64 with the [shared build settings](../../../../README.md#build-and-run).
We used reference BLAS and a Core i7-8700K. From this directory run
the [fixed probe](fixed.py) with Python 3.10 or newer, pointing to a
checkout at `1903b73df4`, its shared build and a new output directory.

```sh
taskset -c 0-5 python3 -B fixed.py "$source" "$build" "$out"
```

The [link rules](fixed.mk) keep the original library intact. The
[probe](admission.h.in) pins the caller to CPU 0 and each worker to
a separate core. The driver checks the [sources](sources.csv), code
and writable symbol offsets. It also writes the three uninstrumented
`threads.c` files. Build each separately. Use CPUs 0–5 with one OpenMP
and one OpenBLAS thread. For ordinary runs use
`map-benchmark.R` in full mode with `identity` then `increment`, each
in a fresh process at width two, then five. Number the original, split
and entry builds 0–2. Use orders 012, 210, 021, 120, 102, 201.

For the scheduler comparison use the [parsed probe](../../switches/consecutive/README.md#reproduction)
for `identity`, `increment` and `future`, then `map-benchmark.R` with
`full batch write_scalar write_list` together, at widths two and five
per workload. Finish with the [queue](../../heap-pages/parents/reuse/queue.patch)
at width one. Run all four builds per case and width, numbered from
zero in pairs of original and entry on `1903b73df4`, then on
`068785bb5a`. Repeat 0132, 2310, 1203, 3021 twice. The final comparison
used the same workloads in the six three-build orders with original,
split and shared initialization. Reverse the case and width order on
even rounds in each study.

The measurements archive contains all samples, launch orders, trial
patches, medians and an independent check in `admission/`.
