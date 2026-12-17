# Registering and delivering native thread events

At `7c5edd9e9b` each registration appended to an R list in a private
environment. At `e2068829f1` the event set's handle holds a slot for
each watched future. Each registration adds a value to a chain.
`poll()` fills a result list in registration order within each future.

## Median elapsed milliseconds

| Registrations | Futures | Add before | Add after | Poll before | Poll after | Total before | Total after |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1,024 | 1 | 8.61 | 1.77 | 0.04 | 0.03 | 8.64 | 1.80 |
| 4,096 | 1 | 94.14 | 7.00 | 0.07 | 0.19 | 94.21 | 7.20 |
| 1,024 | 1,024 | 3.53 | 1.85 | 0.86 | 0.09 | 4.40 | 1.94 |
| 4,096 | 4,096 | 14.41 | 7.29 | 4.07 | 0.38 | 18.41 | 7.67 |

Each row includes one poll. The total is the median of the combined
time in each sample. With 4,096 registrations on one future, polling
now takes an extra 0.12 ms to assemble the result. Registration saves
about 87 ms. Both operations took less time with one registration per
future.

## Median extra cells at the session heap peak

| Registrations | Futures | Ncells before | Ncells after | Vcells before | Vcells after |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,024 | 1 | 38,178 | 18,629 | 533,151 | 2,157 |
| 4,096 | 1 | 144,373 | 73,925 | 7,626,575 | 8,301 |
| 1,024 | 1,024 | 52,500 | 18,629 | 13,943 | 3,692 |
| 4,096 | 4,096 | 209,172 | 73,925 | 55,415 | 14,444 |

The [driver](measure.R) subtracted use at `gc(reset = TRUE)` from
the maximum reported by `gc()` after polling. These counts exclude
the C subscription records. Collections can occur during a sample.

## Reproduction

Use the [same build configuration and machine](../2026-12-17-d7bfd60af1/README.md).
Set the variables below to the build directories for `7c5edd9e9b` and
`e2068829f1`. Run from this directory.

```sh
./run.sh "$before" "$after" rerun.csv
```

The [runner](run.sh) used four fresh processes in both build orders.
Each process prepared 4,096 completed direct futures on one worker,
then warmed up a separate event set for each row. The compiled driver
used `Sys.time()` with JIT disabled. Each set ran seven measured rounds
of registration and polling. All results were checked, including order
for the single future. The [112 samples](samples.csv) include all 14
observations per cell.
