# Unmerged runtime experiments

These measurements and patches are preserved at the 27 December 2026
checkpoint. None of the patches in this directory is applied to the runtime.
They do not establish performance or validation of the combined runtime.

The saved patches and the two `indexing/checks/length-*.txt` records retain
their original bytes. Diff context lines and terminal blank lines belong
to those formats, so `.gitattributes` disables whitespace diagnostics for
those files. Source files use the repository's usual whitespace checks.

Each patch was checked against its parent using a separate Git index and
`git apply --cached --check --whitespace=error`.

| Patch | Parent |
|---|---|
| `mutex/adaptive.patch` | `068785bb5a` |
| `single-cpu/skip.patch` | `068785bb5a` |
| `single-cpu/both.patch` | `068785bb5a` |
| `single-cpu/selector.patch` | `068785bb5a` |
| `single-cpu/combined-selector.patch` | `d86c3e596c` |
| `invocation/finish.patch` | `068785bb5a` |
| `invocation/combined.patch` | `d86c3e596c` |
| `indexing/fast.patch` | `b6fd885b84` |

| Experiment | Decision at this checkpoint | Remaining work |
|---|---|---|
| [Pool mutex and polling](single-cpu/README.md) | Keep experimental. Selecting an ordinary mutex without polling on one allowed CPU helped that series. On six CPUs the selector helped continuous maps and shared writes, while single warm future calls took about 12% longer at width two and 19% longer at width five. | Review the [selector comparison](single-cpu/pick-six/summary.csv), spacing results, CPU use and individual calls before deciding whether to merge. Repeat on the combined runtime if pursuing it. |
| [Promise completion](invocation/README.md) | Keep the existing runtime. Grouping publication helped forced calls with concurrent readers, but compiled arithmetic took roughly 12–19% longer across widths and phases. | No merge is planned from these results. Any further trial needs an independent comparison that addresses the arithmetic cost. |
| [Interpreted scalar extraction](indexing/README.md) | Keep experimental. Distinct-result maps improved, while two-worker identity keep took 3.2% longer and five-worker arithmetic keep took 4.7% longer. | Run the independent combined comparison described in [the repeat plan](repeat/README.md). Custom ALTREP methods can run fewer times. |
| [Spacing between maps](spacing/README.md) | Preserve the completed observations. This comparison does not select a new waiting policy. | Review ordinary R work between calls alongside benchmark bookkeeping and CPU charges after return. |

The [mutex supplement](mutex/README.md) retains the earlier six-round
comparison of ordinary, moved and adaptive mutexes. The four CPU-affinity
series each have four paired rounds. `one` and `six` compare Control,
Adaptive, Skip and Both. `pick-one` and `pick-six` compare Control, Skip,
Both and Selector. The selector chooses the mutex before the first worker
starts, using the CPU affinity inherited by workers.

The ordinary promise and extraction series each have eight paired rounds
at widths zero, two and five. The spacing series has six paired rounds.
The raw CSVs retain their original library paths as recorded identifiers.
The portable checks do not open those paths or require the original R
installation. SHA-256 records identify the tested libraries and sources.

Run the checks from any directory with Python 3.10 or later.

```sh
python3 -B tests/native-thread/evidence/runtime-redesign/pending/trials/verify.py
```

This verifies the copied observations, launch order, pairings and timing
summaries. It also recomputes the mutex supplement from per-process
medians. The compact mutex diagnostic in `locks.csv` is a saved summary;
its raw lock intervals are outside this checkpoint.

The measurement drivers and build-composition script preserve the original
study layout. Their reproduction commands need matched R builds and the
scratch dependencies described in their study notes. Running the portable
checks neither starts R nor builds a library. Generated binaries, object
files and raw Callgrind files are excluded. The extraction profiles retain
the compact text records used by their portable verifier.
