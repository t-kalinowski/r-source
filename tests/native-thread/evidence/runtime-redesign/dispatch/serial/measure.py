"""Measure the two calls in lapply(1:2, identity) with a temporary Linux libR.so."""

import argparse
import csv
import os
import shutil
import subprocess
import sys
from collections import defaultdict
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[1]))
from dispatch.trace import MAIN, TESTS, after, before, calls, instrument

FIELDS = ("apply_ns", "first_ns", "second_ns", "shorter_ns", "clock_ns")


def prepare(build: Path, source: Path, tmp: Path) -> None:
    tmp.mkdir()
    shutil.copy(HERE / "trace.h", tmp)
    invoke = "\ttmp = R_forceAndCall(R_fcall, 1, rho);"
    instrument(source, tmp, "apply.c",
        before("    PROTECT_INDEX pidx, cidx;",
               "    SerialCall *sample = begin_sample(R_GlobalContext->call);\n"
               "    if (sample) sample->start = now_ns();"),
        before("    FUN = checkArgIsSymbol(CADR(args));",
               "    if (sample && n != 2) abort();"),
        before(invoke, "\tif (sample) sample->begin[i] = now_ns();"),
        after(invoke, "\tif (sample) sample->end[i] = now_ns();"),
        after("    UNPROTECT(6);",
              "    if (sample) {\n"
              "        sample->finish = now_ns();\n"
              "        sample->check = now_ns();\n"
              "    }"))
    subprocess.run(["make", "-s", "-C", build / "src/main", "-o", "Makefile",
                    "-f", HERE.parent / "trace.mk", f"source={source}",
                    f"scratch={tmp}", "trace_flags=-DR_USE_SIGNALS=1", "trace"], check=True)


def measure(build: Path, tmp: Path, out: Path, mode: str, trial: int) -> dict[str, dict[str, float]]:
    name = tmp.name
    trace = tmp / f"{trial}.csv"
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1",
               R_LD_LIBRARY_PATH=str(build / "lib"))
    if mode == "traced":
        env.update(R_LD_LIBRARY_PATH=f"{tmp}:{build}/lib", R_SERIAL_TRACE=str(trace))
    report = subprocess.check_output([build / "bin/Rscript", "--vanilla",
        TESTS / "map-benchmark.R", "0", "quick", "identity"], env=env, text=True)
    (out / f"{name}-{mode}-{trial}.csv").write_text(report)
    costs = defaultdict(list)
    for row in csv.DictReader(report.splitlines()):
        costs[row["phase"]].append(float(row["us_per_call"]))
    result = {phase: {f"{mode}_us": median(values)} for phase, values in costs.items()}
    if mode == "ordinary":
        return result

    groups = defaultdict(list)
    with trace.open() as data, (out / f"{name}-calls-{trial}.csv").open("w") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["workload", "phase", "inputs", *FIELDS])
        for row, (work, phase, n) in zip(csv.reader(data), calls(report), strict=True):
            total, first, second, clock = map(int, row)
            assert work == "identity" and n == "2"
            assert total >= first + second and min(first, second, clock) >= 0
            sample = total, first, second, min(first, second), clock
            writer.writerow([work, phase, n, *sample])
            groups[phase].append(sample)
    for phase, timings in result.items():
        timings["calls"] = len(groups[phase])
        timings.update(zip(FIELDS, map(median, zip(*groups[phase])), strict=True))
    return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stock", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--stock-source", type=Path, required=True)
    parser.add_argument("--source", type=Path, default=MAIN.parents[1])
    parser.add_argument("--rounds", type=int, default=6)
    args = parser.parse_args()
    assert args.rounds > 0
    args.output.mkdir(parents=True)
    builds = {"stock": args.stock.resolve(), "candidate": args.candidate.resolve()}
    order = [(name, mode) for name in builds for mode in ("ordinary", "traced")]
    groups = defaultdict(list)
    with TemporaryDirectory() as folder:
        tmp = Path(folder)
        for name, source in zip(builds, (args.stock_source, args.source)):
            prepare(builds[name], source.resolve() / "src/main", tmp / name)
        for trial in range(1, args.rounds + 1):
            results = {(name, mode): measure(builds[name], tmp / name, args.output, mode, trial)
                       for name, mode in order}
            for name in builds:
                for phase, values in results[name, "traced"].items():
                    groups[name, phase].append(results[name, "ordinary"][phase] | values)
            order.reverse()

    summary = []
    for (name, phase), rows in groups.items():
        count, = {r["calls"] for r in rows}
        row = dict(build=name, phase=phase, rounds=len(rows), calls=count)
        for field in ("ordinary_us", "traced_us", *FIELDS):
            values = [r[field] for r in rows]
            center = median(values)
            key, unit = field.split("_")
            row[field] = round(center, 4)
            row[f"{key}_mad_{unit}"] = round(median(abs(t - center) for t in values), 4)
        summary.append(row)
    with (args.output / "summary.csv").open("w") as stream:
        writer = csv.DictWriter(stream, list(summary[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(summary)


if __name__ == "__main__":
    main()
