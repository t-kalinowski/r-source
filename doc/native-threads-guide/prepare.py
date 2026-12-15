"""Embed one matched stock/candidate benchmark run in the offline guide."""

import csv
import json
import math
from pathlib import Path
from statistics import median

PROJECT = Path(__file__).resolve().parent
RUN = "2026-12-15-5b762a2d2c"
EVIDENCE = PROJECT.parents[1] / "tests/native-thread/evidence" / RUN


def read_parallel() -> dict[str, dict[int, dict[str, float]]]:
    series: dict[str, dict[int, dict[str, float]]] = {}
    with (EVIDENCE / "parallel/medians.csv").open() as handle:
        for row in csv.DictReader(handle):
            sample = {key: float(value) for key, value in row.items()
                      if key not in ("threads", "workload") and value != "NA"}
            series.setdefault(row["workload"], {})[int(row["threads"])] = sample
    for width in (0, 1, 2, 4, 6, 8):
        with (EVIDENCE / f"parallel/runtime-{width}.csv").open() as handle:
            rows = list(csv.DictReader(handle))
        for workload in ("loop", "allocate", "allocate_and_collect", "map_200"):
            run = [row for row in rows if row["workload"] == workload]
            assert [int(row["iteration"]) for row in run] == [1, 2, 3, 4, 5]
            sample = series[workload][width]
            elapsed = [float(row["elapsed"]) for row in run]
            assert math.isclose(median(elapsed), sample["elapsed"])
            assert math.isclose(sample["speedup"],
                                series[workload][0]["elapsed"] / sample["elapsed"])
            sample.update(min_seconds=min(elapsed), max_seconds=max(elapsed))
    return series


def main() -> None:
    serial = json.loads((EVIDENCE / "serial/serial-comparison.json").read_text())
    data = {"run": RUN, "parallel": read_parallel(), "serial": serial}
    encoded = json.dumps(data, allow_nan=False, separators=(",", ":"))
    (PROJECT / "_measurements.html").write_text(
        f'<script type="application/json" id="measurements">{encoded}</script>\n'
    )


if __name__ == "__main__":
    main()
