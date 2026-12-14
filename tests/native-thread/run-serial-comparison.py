#!/usr/bin/env python3
"""Run the same warmed serial benchmark in ABBA process order."""
import argparse
import csv
import io
import json
from pathlib import Path
import statistics
import subprocess


def rows_from_log(path):
    text = Path(path).read_text().split("\n# Session", 1)[0]
    return list(csv.DictReader(io.StringIO(text)))


def summarize(rows):
    grouped = {}
    for row in rows:
        grouped.setdefault(row["workload"], []).append(float(row["elapsed"]))
    return {name: {
        "median_seconds": statistics.median(values),
        "minimum_seconds": min(values), "maximum_seconds": max(values),
        "repetitions": len(values),
    } for name, values in grouped.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream_rscript")
    parser.add_argument("candidate_rscript")
    parser.add_argument("--output", type=Path, default=Path("serial-final"))
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    script = Path(__file__).resolve().with_name("baseline.R")
    executables = {"baseline": args.upstream_rscript, "candidate": args.candidate_rscript}
    collected = {"baseline": [], "candidate": []}
    counts = {"baseline": 0, "candidate": 0}
    order = ["baseline", "candidate", "candidate", "baseline"]
    for name in order:
        counts[name] += 1
        logfile = args.output / f"{name}-{counts[name]}.log"
        print(f"Running {name}, batch {counts[name]}", flush=True)
        with logfile.open("w") as handle:
            subprocess.run([executables[name], "--vanilla", str(script)],
                           stdout=handle, stderr=subprocess.STDOUT, check=True)
        collected[name].extend(rows_from_log(logfile))
    result = {name: summarize(rows) for name, rows in collected.items()}
    result["elapsed_ratio_candidate_over_baseline"] = {
        name: result["candidate"][name]["median_seconds"] / value["median_seconds"]
        for name, value in result["baseline"].items()
    }
    result["protocol"] = {"process_order": order, "batches_per_build": 2,
                          "warm_repetitions_per_batch": 7,
                          "note": "Container timings; no confidence claim from overlapping/noisy samples."}
    (args.output / "serial-comparison.json").write_text(json.dumps(result, indent=2))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
