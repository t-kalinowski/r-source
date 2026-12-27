"""Time the two sides of swapcontext in a disposable Linux libR.so."""

import argparse
import csv
import os
import shutil
import subprocess
import sys
from collections import defaultdict
from pathlib import Path
from statistics import quantiles
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from dispatch.trace import MAIN, after, instrument

N = 4096


def transfer(args: str, kind: str) -> tuple[str, str]:
    swap = f"    if (swapcontext({args})) abort();"
    return swap, f"    trace_depart(s->worker_index, {kind});\n{swap}\n    trace_arrive();"


def build_trace(build: Path, source: Path, tmp: Path) -> None:
    if not (build / "lib/libR.so").is_file():
        raise ValueError("Use a completed --enable-R-shlib build")
    shutil.copy(HERE / "trace.h", tmp)
    instrument(source, tmp, "live.c",
        after("    R_live_init_bytecode();", "    atexit(trace_report);"),
        after("static void run_stacks(void)\n{", "    trace_arrive();"),
        transfer("&s->context, &s->caller", 'c ? "park" : "exit"'),
        transfer("&s->caller, &s->context", 'job->interpreter ? "resume" : "enter"'))
    subprocess.run(["make", "-s", "-C", build / "src/main", "-o", "Makefile",
                    "-f", HERE.parent / "dispatch/trace.mk", f"source={source}",
                    f"scratch={tmp}", "trace"], check=True)


def measure(build: Path, tmp: Path, workload: str, out: Path) -> None:
    path = out / f"{workload}.csv"
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1",
               R_LD_LIBRARY_PATH=f"{tmp}:{build}/lib", R_SWITCH_TRACE=str(path))
    subprocess.run([build / "bin/Rscript", "--vanilla", HERE / "workload.R",
                    workload, str(N)], check=True, env=env)
    times = defaultdict(list)
    with path.open() as stream:
        for row in csv.DictReader(stream):
            times[row["kind"]].append(int(row["ns"]))
            times["clock"].append(int(row["clock_ns"]))
    assert len(times["enter"]) == len(times["exit"])
    if workload == "map":
        assert N <= len(times["enter"]) <= 2 * N
        assert "park" not in times and "resume" not in times
        pair = "enter", "exit"
    else:
        assert len(times["enter"]) == N + 1
        assert len(times["park"]) == len(times["resume"]) == N
        pair = "park", "resume"
    # Map runners enter and exit in order within each worker. Only one
    # parent waits, so each park pairs with its corresponding resumption.
    a, b = pair
    times[f"{a}+{b}"] = [x + y for x, y in zip(times[a], times[b], strict=True)]
    for kind, values in times.items():
        assert min(values) >= 0
        q1, med, q3 = quantiles(values, n=4, method="inclusive")
        print(f"{workload},{kind},{len(values)},{q1:.1f},{med:.1f},{q3:.1f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--source", type=Path, help="source checkout of the shared build")
    args = parser.parse_args()
    out = args.output.resolve()
    out.mkdir(parents=True)
    build = args.build.resolve()
    source = (args.source / "src/main").resolve() if args.source else MAIN
    with TemporaryDirectory() as scratch:
        tmp = Path(scratch)
        build_trace(build, source, tmp)
        print("workload,kind,count,q1_ns,median_ns,q3_ns")
        for workload in ("map", "wait"):
            measure(build, tmp, workload, out)
