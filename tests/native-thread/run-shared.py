"""Time the same fixed work on pristine R and the worker pool."""

import argparse
from collections import defaultdict
import csv
import os
from pathlib import Path
from statistics import median
import subprocess


def measure(executable: Path, path: Path, script: str, *args: str) -> list[dict[str, str]]:
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1")
    with path.open("w") as output:
        subprocess.run([executable, "--vanilla", Path(__file__).with_name(script), *args],
                       stdout=output, env=env, check=True)
    with path.open() as handle:
        return list(csv.DictReader(handle))


def compare_maps(args: argparse.Namespace) -> None:
    builds = {"stock": args.stock}
    if args.baseline:
        builds["baseline"] = args.baseline
    builds["candidate"] = args.candidate
    runs = [(name, 0) for name in builds]
    runs += [(name, width) for width in args.widths for name in builds if name != "stock"]
    profile = "quick" if args.quick else "full"
    groups = defaultdict(list)
    for batch in range(1, args.rounds + 1):
        for name, width in runs:
            path = args.output / f"{name}-w{width}-{batch}.csv"
            print(f"Running {path.name}", flush=True)
            rows = measure(builds[name], path, "map-benchmark.R", str(width),
                           profile, *args.cases)
            for row in rows:
                groups[name, width, row["workload"], row["phase"]].append(row)
        runs.reverse()

    times = {key: median(float(row["us_per_call"]) for row in rows)
             for key, rows in groups.items()}
    summary = []
    for (name, width, case, phase), rows in groups.items():
        us = times[name, width, case, phase]
        mad = median(abs(float(row["us_per_call"]) - us) for row in rows)
        serial = times[name, 0, case, phase] / us
        base = times["baseline", width, case, phase] / us if args.baseline else None
        single = times.get((name, 1, case, phase))
        inputs = int(rows[0]["inputs"])
        # Availability of counters differs by revision and phase. Keep
        # missing values distinct from measured zeroes in the report.
        counters = {
            field: median(float(row[field]) for row in rows)
            if rows[0][field] != "NA" else "NA"
            for field in ("elapsed_ms", "cpu_ms", "timer_us", "idle_cpu_ms",
                          "rss_kib", "peak_kib", "retained_kib", "reclaim_ms",
                          "auto_gc", "gc_ms", "requests", "session_requests",
                          "worker_pages", "worker_gc", "park_ms", "gc_wait_ms",
                          "gc_pause_ms")
        }
        summary.append(dict(
            build=name, width=width, workload=case, phase=phase, samples=len(rows),
            calls=rows[0]["calls"], inputs=inputs, us_per_call=us, mad_us=mad,
            inputs_per_second=inputs * 1e6 / us, **counters,
            speedup_lapply=serial, speedup_stock=times["stock", 0, case, phase] / us,
            speedup_baseline=base,
            speedup_width_one=single / us if width and single is not None else None))
        if name == "candidate" and width:
            comparison = f"  {base:.2f}x baseline" if base is not None else ""
            print(f"  w{width} {case:10} {phase:6} {us:9.2f} us/call"
                  f"  {serial:.2f}x lapply{comparison}")
    with (args.output / "summary.csv").open("w") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(summary[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(summary)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stock", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--maps", action="store_true", help="compare isolated and sustained maps")
    parser.add_argument("--baseline", type=Path, help="previous threaded Rscript for --maps")
    parser.add_argument("--quick", action="store_true", help="shorten continuous map batches")
    parser.add_argument("--widths", nargs="+", type=int, choices=range(1, 9), default=[1, 2, 5])
    parser.add_argument("--cases", nargs="+", default=[], help="map workloads to include")
    parser.add_argument("--rounds", type=int, default=2, help="reverse run order each round")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    if args.maps:
        if args.rounds < 1:
            parser.error("--rounds must be positive")
        compare_maps(args)
        return
    for width in range(6):
        rows = measure(args.candidate if width else args.stock, args.output / f"w{width}.csv",
                       "shared-benchmark.R", str(width))
        print(f"width {width} (0 uses stock R)", flush=True)
        for key in dict.fromkeys(row["workload"] for row in rows):
            times = [float(row["elapsed_ms"]) for row in rows if row["workload"] == key]
            assert len(times) == 5
            print(f"  {key:18} {median(times):8.2f} ms")


if __name__ == "__main__":
    main()
