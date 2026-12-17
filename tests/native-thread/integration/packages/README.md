# Running package routines on direct workers

A binary that loads in the main session may use process-wide state. The
[direct worker API](../../../../doc/native-threads.md#package-author-opt-in)
lets a package author opt in individual registered routines after checking
their callees. These two experiments use stock R headers and the existing
registration ABI. The changes are local to the packages.

## Run the examples

On Linux with glibc, install the usual R package build tools, curl, GNU
patch and sha256sum. From the repository root, run

```sh
tests/native-thread/integration/packages/run.sh \
    /path/to/fork/bin/Rscript /path/to/stock/bin/R
```

The [script](run.sh) checks the SHA-256 of each source archive, applies the
patches in a temporary directory and builds both packages with stock R
4.6.2. Stock R writes reference results. The fork loads the same binaries,
checks the main session, then runs [the worker tests](check.R). The
temporary library is removed on exit. No changes to your package library
are needed.

## Six type and identity checks

The [rlang 1.3.0 patch](rlang.patch) adds a visible
`R_ThreadSharedMethods_v1` table. Five predicates inspect the type and
return logical constants initialized by the package. `is_reference()`
compares two pointers and returns a scalar logical. Their implementations
stay unchanged. Each entry repeats the name, address and argument count
from the normal registration. Stock R ignores the extra table.

Four jobs made 7,000 calls. A parallel map also matched stock R.
`is_integer()` stayed available to the session and was rejected on the
worker because it was absent from the table.

## Row and column medians

Both `matrixStats::rowMedians()` and `matrixStats::colMedians()` call
the same native routine. Adding its registration alone failed with
`cannot modify a shared object`. The original code used writable accessors
even for reads.

The [matrixStats 1.6.0 patch](matrixStats.patch) reads dimensions with
`INTEGER_ELT` and obtains a read-only pointer to the matrix for each row
or column. It finishes using that pointer before checking for interrupts.
It duplicates optional index vectors for the existing validator, uses
`R_alloc` for scratch space and puts names on the private result with
`setAttrib`. The partial sorts work on private buffers.

Four jobs and 64 map elements matched the reference, including integer and
double matrices, names, missing values and subsets. Invalid indices gave
the same error. The next call succeeded and the inputs stayed unchanged.
The package's `rowMedians.R`, `rowMedians_subset.R` and
`argument_validation.R` also passed in both main sessions.

## Scope

On Ubuntu 24.04 x86-64, Helgrind reported no races on the worker test.
Memcheck found no invalid accesses or definite leaks. It marked 1,472
bytes of pthread thread-local storage as possibly lost at exit. A control
using four workers and only `mtlapply(1:8, identity)` gave the same report.

The [200-package study](../../compatibility/README.md) used unmodified
binaries. Its rlang operation exercises a different code path. Neither
experiment establishes safety for a whole package or for calls to R from
threads that a package starts itself.
