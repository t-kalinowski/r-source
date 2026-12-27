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
        after("static void run_job(RLiveJob *job, RLiveStacks *stacks)\n{",
              "    if (job->map) ++maps_started; else ++futures_started;"),
        transfer("&s->context, &s->caller", 'c ? "park" : "exit"'),
        transfer("&s->caller, &s->context", 'job->interpreter ? "resume" : "enter"'))
    subprocess.run(["make", "-s", "-C", build / "src/main", "-o", "Makefile",
                    "-f", HERE.parent / "dispatch/trace.mk", f"source={source}",
                    f"scratch={tmp}", "trace"], check=True)


def measure(build: Path, tmp: Path, workload: str, out: Path) -> dict[str, str | int]:
    path = out / f"{workload}.csv"
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1",
               R_LD_LIBRARY_PATH=f"{tmp}:{build}/lib", R_SWITCH_TRACE=str(path))
    subprocess.run([build / "bin/Rscript", "--vanilla", HERE / "workload.R",
                    workload, str(N)], check=True, env=env)
    workers, times = defaultdict(list), defaultdict(list)
    with path.open() as stream:
        for row in csv.DictReader(stream):
            kind, ns = row["kind"], int(row["ns"])
            worker = int(row["worker"])
            workers[worker].append((kind, int(row["maps"]), int(row["futures"]), ns))
            times[kind].append(ns)
            times["clock"].append(int(row["clock_ns"]))
    entries = len(times["enter"])
    assert entries == len(times["exit"])
    if workload == "map":
        # A worker can execute more than one runner between transfers.
        # Counts must advance only while on the evaluation stack.
        jobs = 0
        for events in workers.values():
            last = 0
            for start, end in zip(events[::2], events[1::2], strict=True):
                assert start[:3] == ("enter", last, 0)
                assert end[0] == "exit" and end[1] > last and end[2] == 0
                times["enter+exit"].append(start[3] + end[3])
                last = end[1]
            jobs += last
        assert N <= jobs <= 2 * N
    else:
        # Only the waiting parent's worker can run the child.
        jobs = N + 1
        assert set(workers) == {0} and entries == jobs
        events = workers[0]
        assert len(events) == 4 * N + 2
        assert events[0][:3] == ("enter", 0, 0)
        assert events[-1][:3] == ("exit", 0, jobs)
        for i in range(1, N + 1):
            park, child, done, resume = events[4*i-3:4*i+1]
            assert park[:3] == ("park", 0, i)
            assert child[:3] == ("enter", 0, i)
            assert done[:3] == ("exit", 0, i + 1)
            assert resume[:3] == ("resume", 0, i + 1)
            times["park+resume"].append(park[3] + resume[3])
    for kind, values in times.items():
        assert min(values) >= 0
        if len(values) == 1:
            print(f"{workload},{kind},1,,{values[0]},")
        else:
            q1, med, q3 = quantiles(values, n=4, method="inclusive")
            print(f"{workload},{kind},{len(values)},{q1:.1f},{med:.1f},{q3:.1f}")
    return dict(workload=workload, calls=N, jobs=jobs, physical_pairs=entries,
                avoided_pairs=jobs-entries, park_resume_pairs=len(times["park"]))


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
        counts = [measure(build, tmp, w, out) for w in ("map", "wait")]
    with (out / "counts.csv").open("w") as stream:
        writer = csv.DictWriter(stream, list(counts[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(counts)
