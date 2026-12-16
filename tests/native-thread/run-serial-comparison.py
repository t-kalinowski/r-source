#!/usr/bin/env python3
"""Compare stock and candidate serial R, optionally with a warmed idle pool."""
import argparse
import csv
import io
import json
from pathlib import Path
import statistics
import subprocess


def rows_from_log(path: Path) -> list[dict[str, str]]:
    text = Path(path).read_text().split("\n# Session", 1)[0]
    return list(csv.DictReader(io.StringIO(text)))


def summarize(rows: list[dict[str, str]]) -> dict[str, dict[str, float]]:
    grouped = {}
    for row in rows:
        grouped.setdefault(row["workload"], []).append(float(row["elapsed"]))
    return {name: {
        "median_seconds": statistics.median(values),
        "minimum_seconds": min(values), "maximum_seconds": max(values),
        "repetitions": len(values),
    } for name, values in grouped.items()}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream_rscript")
    parser.add_argument("candidate_rscript")
    parser.add_argument("--output", type=Path, default=Path("serial-final"))
    parser.add_argument("--idle-workers", type=int, choices=range(1, 9),
                        help="also measure the candidate with this many idle direct workers")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    script = Path(__file__).resolve().with_name("baseline.R")
    executables = {"baseline": args.upstream_rscript, "candidate": args.candidate_rscript}
    if args.idle_workers:
        executables["idle"] = args.candidate_rscript
    collected = {name: [] for name in executables}
    counts = dict.fromkeys(executables, 0)
    order = [*executables, *reversed(executables)]
    for name in order:
        counts[name] += 1
        logfile = args.output / f"{name}-{counts[name]}.log"
        print(f"Running {name}, batch {counts[name]}", flush=True)
        with logfile.open("w") as handle:
            command = [executables[name], "--vanilla", str(script)]
            if name == "idle":
                command.append(str(args.idle_workers))
            subprocess.run(command, stdout=handle, stderr=subprocess.STDOUT, check=True)
        collected[name].extend(rows_from_log(logfile))
    result = {name: summarize(rows) for name, rows in collected.items()}
    expected = [(r["workload"], r["result"]) for r in collected["baseline"]]
    for mode in executables:
        if mode == "baseline":
            continue
        assert [(r["workload"], r["result"]) for r in collected[mode]] == expected
        result[f"elapsed_ratio_{mode}_over_baseline"] = {
            name: result[mode][name]["median_seconds"] / value["median_seconds"]
            for name, value in result["baseline"].items()
        }
    result["protocol"] = {"process_order": order, "batches_per_build": 2,
                          "warm_repetitions_per_batch": 7,
                          "idle_workers": args.idle_workers,
                          "note": "Local timings. No confidence claim from overlapping samples."}
    (args.output / "serial-comparison.json").write_text(json.dumps(result, indent=2))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
