#!/usr/bin/env python3
"""Summarize raw baseline.R output; optionally compare a second R build."""
import argparse
import csv
import io
import json
from pathlib import Path
from statistics import median


def read_results(path):
    text = Path(path).read_text().split("\n# Session", 1)[0]
    rows = list(csv.DictReader(io.StringIO(text)))
    result = {}
    for row in rows:
        result.setdefault(row["workload"], []).append(float(row["elapsed"]))
    return {name: {"median_seconds": median(times), "minimum_seconds": min(times),
                   "maximum_seconds": max(times), "repetitions": len(times)}
            for name, times in result.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline")
    parser.add_argument("candidate", nargs="?")
    args = parser.parse_args()
    result = {"baseline": read_results(args.baseline)}
    if args.candidate:
        result["candidate"] = read_results(args.candidate)
        if result["baseline"].keys() != result["candidate"].keys():
            raise ValueError("Workload sets differ")
        result["elapsed_ratio_candidate_over_baseline"] = {
            name: result["candidate"][name]["median_seconds"] / record["median_seconds"]
            for name, record in result["baseline"].items()
        }
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
