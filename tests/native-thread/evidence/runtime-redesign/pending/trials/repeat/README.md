# Pending independent extraction comparison

The combined-runtime extraction comparison has not run. `compose.py`
preserves the prepared build recipe, including its assertions about the
translation units changed since the control. It has no selected revision
or timing results at this checkpoint.

Start from a clean, committed copy of the combined runtime. Build matched
control and trial libraries, applying only [the extraction patch](../indexing/fast.patch)
to the trial. Keep compiler options, BLAS, link order and CPU affinity
the same. Verify the public indexing fixture and ordinary map checks on
both libraries before timing.

Repeat reversed paired rounds for identity, increment, named and distinct
results, balanced arithmetic and uneven arithmetic at widths zero, one,
two and five. Keep single calls, dropping results and retaining results
separate. Check the earlier identity and arithmetic regressions as well as
the distinct-result gains. Recompute the summaries from raw observations
with [the portable verifier](../operations/verify.py).

The saved composition script expects the original scratch layout under
`W`, including `combined-source`, `overlay-c.py`, `design-projection/fast`
and the previously checked build inputs. It deliberately rejects a source
tree that differs from those assumptions. For a fresh workspace, make new
matched full builds and record the tested revision and library hashes.
