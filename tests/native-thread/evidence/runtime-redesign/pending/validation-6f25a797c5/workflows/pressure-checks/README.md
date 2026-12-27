# Supplemental heap-limit checks

Run the 45 cases with Python 3.8 or newer and an R build that supports
threaded evaluation. Install the `threadpolicy` fixture as described
in `tests/native-thread/README.md` and include its library in `R_LIBS`.
Each case starts a fresh `Rscript --vanilla` process. The runner
inherits the library paths and sanitizer settings of its caller.

```sh
python3 -B run.py /path/to/Rscript > regular.log
python3 -B run.py --list | sed 's/^/PASS /' | diff -u - regular.log
```

The first command stops on a failed assertion, missing completion message, sanitizer diagnostic or 90-second timeout. The second checks every case name in order. Use a separate log for each build.

- `future` and `map` check node and vector limits, retained objects and reclaimable temporary vectors.
- `batched` and `lazy` cover unpublished answers and errors during argument evaluation.
  In `batched-alias` the caller retains the second job's input. In
  `batched-dropped` the second answer alone retains that vector, so
  the collector has room to keep the first answer.
- `pressure` checks shared writes, oversized error conditions and exclusive execution with zero or 24 MiB of discarded vectors.
- `share` checks interrupted writes, retrying promises, aliasing, nested arguments and competing map writers.
- `input` checks whether the caller retains a completed job's input.
- `promote` checks exclusive execution triggered by a shared promise or a seed assignment.
- `access` and `nodes` check retries, native callbacks and random draws after a failed request.
