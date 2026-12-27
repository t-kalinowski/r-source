"""Prepare the recorded studies, examples and script downloads for Quarto."""

import csv
import json
import math
import os
import shutil
import subprocess
from pathlib import Path
from statistics import median

PROJECT = Path(__file__).resolve().parent
RUN = "2026-12-23-af6c8ed70b"
CALLER_RUN = "2026-12-23-f0731857c0"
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


def read_examples() -> dict[str, dict[int, list[float]]]:
    with (EVIDENCE / "stock.csv").open() as handle:
        stock = list(csv.DictReader(handle))
    with (EVIDENCE / "examples.csv").open() as handle:
        rows = list(csv.DictReader(handle))
    series = {}
    for name in ("pi_map", "pi_futures", "bootstrap", "loops", "lexical", "uneven", "tiny", "allocate"):
        reference = "pi_map" if name == "pi_futures" else name
        times = [float(r["ms"]) for r in stock if r["name"] == reference]
        assert len(times) == 30
        series[name] = {}
        for width in range(1, 6):
            medians = [median(times)]
            for mode in ("before", "after"):
                group = [r for r in rows if r["name"] == name and r["lane"] == str(width)
                         and r["mode"] == mode]
                assert [int(r["block"]) for r in group] == list(range(1, 7))
                medians.append(median(float(r[f"ms.{i}"]) for r in group for i in range(1, 6)))
            series[name][width] = medians
    return series


def read_pages() -> dict[str, dict[int, list[float]]]:
    with (EVIDENCE / "pages.csv").open() as handle:
        rows = [r for r in csv.DictReader(handle) if r["sample"] != "0"]
    expected = [(block, sample) for block in range(1, 5) for sample in range(1, 6)]
    series = {}
    for name in ("scalar", "closure", "cells", "temporary"):
        series[name] = {}
        for width in range(1, 6):
            runs = [r for r in rows if r["workload"] == name and int(r["width"]) == width]
            jobs = {int(r["jobs"]) for r in runs}
            assert len(jobs) == 1
            counts: list[float] = [jobs.pop()]
            for mode in ("before", "after"):
                group = [r for r in runs if r["mode"] == mode]
                assert [(int(r["block"]), int(r["sample"])) for r in group] == expected
                counts.append(median(int(r["pages"]) for r in group))
            series[name][width] = counts
    return series


def read_caller() -> dict[str, list[float]]:
    directory = EVIDENCE.parent / CALLER_RUN
    with (directory / "readers.csv").open() as handle:
        reads = [r for r in csv.DictReader(handle) if r["mode"] == "after" and r["sample"] != "0"]
    series = {}
    for name in ("argument", "free"):
        series[name] = []
        for active in ("FALSE", "TRUE"):
            group = [r for r in reads if r["id"] == name and r["active"] == active]
            assert len(group) == 30 and all(r["session"] == "0" for r in group)
            series[name].append(median(float(r["ms"]) for r in group))
    with (directory / "writers.csv").open() as handle:
        writes = [r for r in csv.DictReader(handle) if r["mode"] == "after" and r["sample"] != "0"
                  and r["work"] == "read" and r["width"] == "5"]
    assert len(writes) == 12
    series["write"] = [median(float(r[key]) for r in writes) for key in ("median", "p99")]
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


def read_packages() -> dict[str, dict[str, int]]:
    report = json.loads((EVIDENCE / "packages.json").read_text())
    assert report["commit"].startswith(RUN[11:])
    assert report["standard"]["status"] == report["warm_supplement"]["status"] == "pass"
    paths = report["standard"]["worker_paths"]
    for width, jobs in (("1", 200), ("2", 348), ("5", 870)):
        row = paths[width]
        assert row["jobs"] == row["no_pause"] + row["resumed"] + row["promoted"] == jobs
    return paths


def main() -> None:
    root = PROJECT.parents[1]
    downloads = PROJECT / "downloads"
    downloads.mkdir(exist_ok=True)
    for source in (root / "doc/native-threads-site/compare.R",
                   root / "tests/native-thread/bootstrap-scaling.R",
                   EVIDENCE.parent / "examples/coordination.R",
                   EVIDENCE.parent / "examples/publish.R"):
        shutil.copyfile(source, downloads / source.name)

    fragments = PROJECT / "_generated"
    fragments.mkdir(exist_ok=True)
    version = os.environ.get("R_THREADS_VERSION", "dev")
    command = ["Rscript", "--vanilla", "doc/native-threads-site/index.R", version]
    if version != "dev":
        # Generate the published tables with the R build offered for download.
        command = ["docker", "run", "--rm", "--network", "none",
                   "--user", f"{os.getuid()}:{os.getgid()}", "-w", "/source",
                   "-v", f"{root}:/source:ro", "-v", f"{fragments}:/source/{fragments.relative_to(root)}",
                   f"r-threads:{version}", *command]
    subprocess.run(command, cwd=root, check=True)

    data = {"run": RUN, "packages": read_packages(), "parallel": read_parallel(), "serial": read_serial(),
            "collections": read_collections(), "examples": read_examples(), "pages": read_pages(),
            "callerRun": CALLER_RUN, "caller": read_caller()}
    encoded = json.dumps(data, allow_nan=False, separators=(",", ":"))
    (PROJECT / "_measurements.html").write_text(
        f'<script type="application/json" id="measurements">{encoded}</script>\n'
    )


if __name__ == "__main__":
    main()
