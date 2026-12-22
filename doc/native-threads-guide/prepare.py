"""Embed one matched stock/candidate benchmark run in the offline guide."""

import csv
import json
import math
from pathlib import Path
from statistics import median

PROJECT = Path(__file__).resolve().parent
RUN = "2026-12-22-2005a248a3"
EVIDENCE = PROJECT.parents[1] / "tests/native-thread/evidence" / RUN


def read_parallel() -> dict[str, dict[int, dict[str, float]]]:
    series: dict[str, dict[int, dict[str, float]]] = {}
    for width in range(6):
        with (EVIDENCE / f"parallel/w{width}.csv").open() as handle:
            rows = list(csv.DictReader(handle))
        assert len(rows) == (65 if width else 20)
        assert all(int(row["threads"]) == width for row in rows)
        for workload in dict.fromkeys(row["workload"] for row in rows):
            run = [row for row in rows if row["workload"] == workload]
            assert [int(row["sample"]) for row in run] == [1, 2, 3, 4, 5]
            assert len({row["units"] for row in run}) == 1
            sample = {key: median(float(row[key]) for row in run)
                      for key, value in run[0].items()
                      if key not in ("workload", "threads", "sample", "elapsed_ms") and value != "NA"}
            # proc.time() has millisecond resolution on this host. Subtracting
            # its seconds can leave a fractional tail that breaks ties.
            elapsed = [round(float(row["elapsed_ms"])) for row in run]
            sample.update(elapsed_ms=median(elapsed),
                          min_ms=min(elapsed), max_ms=max(elapsed))
            series.setdefault(workload, {})[width] = sample
            if workload.startswith(("map_", "jobs_")):
                stock = series[workload.replace("jobs_", "map_")][0]
                sample["speedup"] = stock["elapsed_ms"] / sample["elapsed_ms"]
    return series


def read_serial() -> dict[str, dict[str, float]]:
    summary = json.loads((EVIDENCE / "serial/serial-comparison.json").read_text())
    assert summary["protocol"]["idle_workers"] == 4
    series: dict[str, dict[str, float]] = {}
    for mode in ("baseline", "candidate", "idle"):
        rows = []
        for batch in (1, 2):
            with (EVIDENCE / f"serial/{mode}-{batch}.csv").open() as handle:
                rows.extend(csv.DictReader(handle))
        for workload, stats in summary[mode].items():
            times = [float(row["elapsed"]) for row in rows if row["workload"] == workload]
            assert len(times) == 14
            assert math.isclose(median(times), stats["median_seconds"])
            series.setdefault(mode, {})[workload] = median(times) * 1000
    return series


def read_collections() -> dict[str, dict[int, dict[str, float]]]:
    with (EVIDENCE / "collections.csv").open() as handle:
        rows = list(csv.DictReader(handle))
    expected = {(r, b) for r in range(1, 4) for b in range(1, 11)}
    series = {}
    for name in ("pi", "bootstrap", "allocate", "both", "return"):
        series[name] = {}
        for width in range(1, 6):
            group = [r for r in rows if r["workload"] == name and int(r["width"]) == width]
            assert len(group) == len(expected)
            assert {(int(r["round"]), int(r["batch"])) for r in group} == expected
            series[name][width] = {
                key: sum(float(r[key]) for r in group)
                for key in ("private", "young", "joint", "joint_ms", "elapsed_ms")
            }
    return series


def main() -> None:
    data = {"run": RUN, "parallel": read_parallel(), "serial": read_serial(),
            "collections": read_collections()}
    encoded = json.dumps(data, allow_nan=False, separators=(",", ":"))
    (PROJECT / "_measurements.html").write_text(
        f'<script type="application/json" id="measurements">{encoded}</script>\n'
    )


if __name__ == "__main__":
    main()
