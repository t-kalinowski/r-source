# Checking compact sequence classes

We left ALTREP dispatch unchanged. At width two, the median paired elapsed
ratio was 0.945 for compact integer scans and 1.138 for increment maps.
Even scans of ordinary integer vectors, whose element reads skip ALTREP,
varied from 1.088 at width two to 0.917 at width five. Other processes
used an average of 2.8 of the six selected CPUs during the trial.

[Results](summary.csv) give median elapsed and process CPU milliseconds
per batch, with unscaled median absolute deviations (MAD). Ratios are
medians of `direct / control` within rounds. Wins count how often
`direct` took less time across eight pairs. Width zero uses `lapply()`.
Widths two and five use `mtlapply()`.

## Reproduction

Use [matched shared builds](../../../../README.md#build-and-run) of
`58ae7e40cb`. The trial used GCC 13.3, `-g -O2`, glibc 2.39, reference
BLAS and an Intel Core i7-8700K. For `direct`, replace the body of
`compact_sequence()` in `src/main/altrep.c` with the following class
comparisons. This leaves the native callback trust checks in place.

```c
SEXP cls = ALTREP_CLASS(x);
return cls == R_SEXP(R_compact_intseq_class) ||
    cls == R_SEXP(R_compact_realseq_class);
```

Each scan batch in the [benchmark](read.R) runs two maps over ten
references to a 131,072-element vector. The final batch runs 500 maps
of 200 increments. Run each build and width in a fresh process.

```bash
export OMP_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1
probe=tests/native-thread/evidence/runtime-redesign/evaluator/altrep/read.R
taskset -c 0-5 "$build/bin/Rscript" --vanilla "$probe" "$stage" "$width"
```

Run eight rounds with `stage` set to `control` then `direct` at each width
in rounds 1, 4, 5 and 8. Reverse the build order in the other rounds.
Use widths 0, 2, 5 in odd rounds and 5, 2, 0 in even rounds.
