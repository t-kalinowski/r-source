#!/bin/bash
set -euo pipefail
: "${W:?}" "${SRC:?}" "${PREV:?}" "${STOCK:?}" "${BASE:?}" "${OLD:?}" "${B:?}"
test "$B" = "$W/refined"
test -z "${R_LD_LIBRARY_PATH+x}"
cd "$SRC"
git diff --quiet "$(cat "$W/final-rev")" -- src
export R_ENVIRON_USER=/dev/null R_PROFILE_USER=/dev/null
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1
tag=next
study="$W/final-benchmarks"
mkdir -p "$study/completed"

# Every raw directory and utilization record is created once. A failed
# phase is left intact for diagnosis. Pass explicit remaining phases
# after resolving a failure instead of repeating completed measurements.
run_logged() {
    local phase=$1 log=$2
    shift 2
    test ! -e "$log"
    taskset -c 0-5 python3 -B "$W/account.py" "$tag-$phase" "$@" > "$log" 2>&1
    tail -1 "$log"
}

if (( $# )); then
    phases=("$@")
else
    phases=(identity-before recent cumulative parents literal idle serial-cost
            trace park writers memory maps other previous previous-ops
            serial shared owner reports identity-after)
fi

for phase in "${phases[@]}"; do
    marker="$study/completed/$phase"
    test ! -e "$marker"
    echo "Starting $tag $phase"
    case "$phase" in
        identity-before)
            test ! -e "$W/build-identity/refined-before.json"
            python3 -B "$W/build-refined.py" before
            ;;
        recent)
            mkdir "$W/report-$tag"
            cp "$W/joint-study/final/summary.csv" "$W/report-$tag/joint.csv"
            batch="$W/joint-recent"
            run_logged "$phase" "$batch/$tag.log" python3 -B "$batch/run.py" "$batch/$tag"
            python3 -B "$batch/audit.py" "$batch/$tag"
            cp "$batch/$tag/summary.csv" "$W/report-$tag/recent.csv"
            ;;
        cumulative)
            batch="$W/joint-cumulative"
            test -d "$W/report-$tag"
            run_logged "$phase" "$batch/$tag.log" python3 -B "$batch/run.py" "$batch/$tag"
            python3 -B "$batch/audit.py" "$batch/$tag"
            cp "$batch/$tag/summary.csv" "$W/report-$tag/cumulative.csv"
            ;;
        parents)
            run_logged "$phase" "$W/logs/measure-$tag-$phase" python3 -B \
                "$W/parents-study/run.py" "$W/parents-study/$tag" \
                "$BASE" "$OLD" "$W/verified" "$W/selected" "$B"
            test ! -e "$W/parents-study/refined-audit.log"
            taskset -c 0-5 "$B/bin/Rscript" --vanilla "$W/parents-study/audit.R" \
                > "$W/parents-study/refined-audit.log" 2>&1
            test ! -e "$W/logs/parents-audit-$tag"
            python3 -B "$W/parents-study/verify-next.py" "$W/parents-study/$tag" \
                > "$W/logs/parents-audit-$tag"
            tail -4 "$W/logs/parents-audit-$tag"
            ;;
        literal)
            run_logged "$phase" "$W/logs/measure-$tag-$phase" python3 -B \
                "$W/literal-study/run.py" "$W/literal-study/$tag" "$STOCK" "$BASE" "$OLD" "$B"
            python3 -B "$study/verify-literal.py" "$W/literal-study/$tag"
            ;;
        idle)
            run_logged "$phase" "$W/logs/measure-$tag-$phase" python3 -B \
                "$W/idle-study/publish/run.py" "$W/idle-study/$tag" "$STOCK" "$BASE" "$OLD" "$B"
            python3 -B "$W/idle-study/audit.py" "$W/idle-study/$tag"
            ;;
        serial-cost)
            test ! -e "$W/logs/measure-$tag-$phase"
            bash "$W/time-serial-cost.sh" "$tag"
            ;;
        trace|park|writers|memory|maps|other|previous|previous-ops|serial|shared)
            bash "$W/measure-series.sh" "$tag" "$phase"
            ;;
        owner)
            log="$W/logs/measure-$tag-owner"
            test ! -e "$log"
            taskset -c 3 python3 -B "$W/account.py" "$tag-owner" python3 -B \
                "$W/owner-study/run.py" "$tag" > "$log" 2>&1
            tail -1 "$log"
            ;;
        reports)
            test ! -d "$W/trace-summary-$tag"
            python3 -B "$W/summarize-traces.py" "$W/trace-summary-$tag" --tag "$tag"
            python3 -B "$W/report-data.py" "$tag" maps previous serial shared writers memory park
            bash "$W/pair-check.sh" "$tag"
            test ! -e "$W/logs/$tag-design"
            python3 -B "$W/paired-review/audit.py" "$tag" > "$W/logs/$tag-design"
            python3 -B "$W/tables.py" "$tag" maps previous direct serial shared writers memory park
            python3 -B "$W/usage-table.py" "$tag" recent cumulative parents literal idle \
                serial-cost trace park writers memory maps other previous previous-ops serial shared owner
            test ! -e "$W/logs/$tag-speedups"
            python3 -B "$W/speedups.py" "$W/report-$tag" > "$W/logs/$tag-speedups"
            python3 -B "$W/chapter.py" "$tag"
            ;;
        identity-after)
            test ! -e "$W/build-identity/refined-after.json"
            python3 -B "$W/build-refined.py" after
            cmp "$W/build-identity/refined-before.json" "$W/build-identity/refined-after.json"
            ;;
        *)
            echo "Unsupported phase $phase" >&2
            exit 2
            ;;
    esac
    date -u +%FT%TZ > "$marker"
    echo "Completed $tag $phase"
done
