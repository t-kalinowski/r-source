# Final benchmark campaign

The selected runtime source is `6f25a797c5`. Its files match the
`595940359e` checkpoint. The final regular build is `$W/refined`.
This launcher preserves the existing `selected` and `verified`
controls, and uses the matched stock, earlier threaded and previous
redesign builds from `$PREV`.

The script has not started the final timings. Run it only after the
validation, installer and package checks have stopped. No other build,
test, profiler or benchmark process should run concurrently with this
campaign.

## Invocation

Use the environment already used for the validation scripts.

```sh
export W=/tmp/r-runtime-20261227.Wec78avK
export SRC=/home/tomasz/.codex/worktrees/dfc4/r-source
export PREV=/tmp/mtl-dfc4.2AzYm03L
export STOCK="$PREV/stock" BASE="$PREV/baseline" OLD="$PREV/candidate"
export B="$W/refined"
bash "$W/final-benchmarks/run.sh" > "$W/final-benchmarks/campaign.log" 2>&1
```

The launcher fixes the new result tag at `next`. Every raw output and
utilization file must be new. Each completed phase has a timestamp in
`final-benchmarks/completed`. Pass explicit remaining phase names to
continue after investigating a failed phase. It never removes failed
measurements or silently selects another build.

If `build-refined.py before` was already run after regular validation,
omit the `identity-before` phase by passing the remaining phase list.
The matching after record must agree byte for byte.

## Sequence and checks

1. `identity-before` records six interpreter revisions, compiler and
   configuration flags, executable sections, CPU topology and matching
   reference BLAS and LAPACK.
2. `recent` and `cumulative` each run 48 fresh processes in six
   alternating rounds, comparing the new build against `edd2341600`
   and `1370f9facd`. Independent audits check all 2,376 samples,
   252 pairs and 42 summaries per comparison.
3. `parents` runs 60 fresh processes across five builds and audits
   the original 1,000 queued parents and children. `literal` runs
   78 fresh processes. The independent verifier recomputes 10,686
   observations and 91 summaries. `idle` independently checks 1,620
   samples of burst, quiet, idle-control and restart CPU time.
4. `serial-cost`, `trace`, `park`, `writers` and `memory`
   measure their separate costs. Diagnostic trace compilation runs
   within its own phase, before the ordinary map series.
5. `maps`, `other`, `previous` and `previous-ops` run 216 fresh
   processes in six reversed rounds. Each includes stock serial
   controls and same-build `lapply()` at width zero. Maps use widths
   one, two and five. Width one uses the serial map path.
6. `serial`, `shared` and `owner` complete the serial, GC and
   ownership comparisons. Ownership uses one allowed CPU and the
   same stock-built native probe for all builds.
7. `reports` recomputes every ordinary timing summary from raw
   observations, checks all 22,248 ordinary observations and all
   paired rows, checks trace overlap, emits the tables and records
   host CPU and pressure for each series.
8. `identity-after` verifies that all six libraries and build
   settings still match the before record.

Host accounting uses `account.py` and the per-process meter wrappers.
The latter select the candidate through `B`, so they need no path
change. The recent and cumulative scripts explicitly select
`$W/refined`. Parents already support the five-build order, with
the new audit log named `refined-audit.log`.

## Required trace correction

The public dispatch trace command failed before compilation on the
current source because it searched for the old inline pool initializer.
The source now uses `start_pool()`. `trace-fix.patch` updates only
the current-source anchors. Historical baseline and control sources
retain their explicit original anchors.

The red command is in `red-current.log`. The saved patched command
passed on the completed regular build at widths two and five in
`green-current-real`, and on the historical baseline at both widths
in `green-baseline-both`. The overlap verifier classifies the old
format through the standard `old` path label, so
`green-old-baseline-both` points to the latter directory.
The combined verification is in `green-overlap.log`.

The local wrapper preserves the public command's original source
locations while exercising the saved patch. After reviewing and
applying the patch, run `smoke-traces.sh` for the same checks through
the actual public command. Both libraries' executable text remained
unchanged during these disposable builds. These smoke outputs are
correctness checks and supply no final performance comparisons.

## Remaining report work

The launcher produces `report-next/measurements-draft.md`. The
interpretation, measured host load, timer calibration, recent and
cumulative comparisons, literal calls and idle CPU still need to be
written from the actual new results. The drafts retain placeholders.
No report in this directory currently claims the final campaign has
completed.
