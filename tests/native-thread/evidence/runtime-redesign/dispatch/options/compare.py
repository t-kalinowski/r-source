"""Measure the two libraries or recompute paired statistics from rounds.csv."""

import argparse
import csv
import os
import subprocess
import sys
from collections import defaultdict
from collections.abc import Iterator
from itertools import product
from pathlib import Path
from statistics import median, quantiles
from typing import TextIO

HERE = Path(__file__).resolve().parent
BUILDS = ("control", "cached")
WIDTHS = (0, 1, 2)
EXTRAS = (0, 256, 1024)
REPS = dict(first=1, idle=5, warm=21, burst=7, drop=1, keep=1)
CASES = [(work, phase) for work in ("identity", "future") for phase in REPS
         if phase != "first" or work == "identity"]


def schedule() -> Iterator[dict]:
    configs = list(product(WIDTHS, EXTRAS, BUILDS))
    for trial in range(1, 7):
        order = configs if trial % 2 else reversed(configs)
        for rank, (width, extra, build) in enumerate(order, 1):
            yield dict(round=trial, rank=rank, width=width, extra=extra, build=build)


def process(path: Path, config: dict) -> dict:
    line, = path.with_suffix(".log").read_text().splitlines()
    prefix = "Options before setting threads: "
    assert line.startswith(prefix)
    result = dict(config, before_width=int(line[len(prefix):]))
    groups = defaultdict(list)
    with path.open() as stream:
        for row in csv.DictReader(stream):
            assert int(row["width"]) == config["width"]
            groups[row["workload"], row["phase"]].append(row)
    assert list(groups) == CASES
    for (work, phase), samples in groups.items():
        assert len(samples) == REPS[phase]
        key = f"{work}_{phase}"
        result[key + "_us"] = median(float(s["us_per_call"]) for s in samples)
        if phase in ("drop", "keep"):
            row, = samples
            assert int(row["calls"]) == (50000 if work == "identity" else 10000)
            for field in ("cpu_ms", "auto_gc"):
                result[f"{key}_{field}"] = round(float(row[field]))
    return result


def write(stream: TextIO, rows: list[dict]) -> None:
    writer = csv.DictWriter(stream, fieldnames=list(rows[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)


def measure(root: Path, control: Path, cached: Path) -> None:
    libs = dict(control=control / "lib", cached=cached / "lib")
    root.mkdir()
    tmp = root / "tmp"
    tmp.mkdir()
    script = root / "options.R"
    benchmark = HERE.parents[3] / "map-benchmark.R"
    script.write_bytes((HERE / "options.R").read_bytes() + b"\n" + benchmark.read_bytes())
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1", TMPDIR=str(tmp),
               R_PROFILE_USER="/dev/null", R_ENVIRON_USER="/dev/null")
    rows = []
    for cfg in schedule():
        lib = libs[cfg["build"]]
        env.update(EXTRA_OPTIONS=str(cfg["extra"]), EXPECTED_LIBR=str(lib / "libR.so"),
                   R_LD_LIBRARY_PATH=f"{lib}:{control}/lib:/usr/local/lib")
        path = root / f"r{cfg['round']}-{cfg['rank']}.csv"
        with path.open("x") as out, path.with_suffix(".log").open("x") as log:
            subprocess.run([control / "bin/Rscript", "--vanilla", script,
                            str(cfg["width"]), "full", "identity", "future"],
                           stdout=out, stderr=log, cwd=root, env=env, check=True)
        rows.append(process(path, cfg))
    with (root / "rounds.csv").open("x") as stream:
        write(stream, rows)


def compare(path: Path) -> list[dict]:
    by_config = defaultdict(list)
    sizes = set()
    with path.open() as stream:
        for cfg, row in zip(schedule(), csv.DictReader(stream), strict=True):
            assert all(row[k] == str(v) for k, v in cfg.items())
            by_config[cfg["width"], cfg["extra"], cfg["build"]].append(row)
            sizes.add(int(row["before_width"]) - cfg["extra"])
    initial, = sizes
    records = []
    for width, extra in product(WIDTHS, EXTRAS):
        control, cached = [by_config[width, extra, b] for b in BUILDS]
        for work, phase in CASES:
            key = f"{work}_{phase}"
            a, b = [[float(row[key + "_us"]) for row in rows] for rows in (control, cached)]
            ratios = [y / x for x, y in zip(a, b)]
            q1, mid, q3 = quantiles(ratios, n=4, method="inclusive")
            result = dict(width=width, extra=extra, before_width=initial + extra, workload=work,
                          phase=phase, pairs=len(ratios), control_us=median(a), cached_us=median(b),
                          q1=q1, ratio=mid, q3=q3, lower=sum(x < 1 for x in ratios),
                          equal=sum(x == 1 for x in ratios), cached_first=median(ratios[1::2]),
                          cached_last=median(ratios[::2]))
            records.append({k: round(v, 6) if isinstance(v, float) else v
                            for k, v in result.items()})
    return records


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--builds", nargs=2, type=Path, metavar=("CONTROL", "CACHED"))
    args = parser.parse_args()
    directory = args.directory.resolve()
    if args.builds:
        measure(directory, *(p.resolve() for p in args.builds))
    write(sys.stdout, compare(directory / "rounds.csv"))
