"""Trace the quick public map benchmark using a disposable libR.so."""

import argparse
import csv
import os
import shutil
import subprocess
from collections import defaultdict
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory
from typing import Iterator

HERE = Path(__file__).resolve().parent
TESTS = HERE.parents[2]
MAIN = HERE.parents[4] / "src/main"


def before(anchor: str, code: str) -> tuple[str, str]:
    return anchor, code + "\n" + anchor


def after(anchor: str, code: str) -> tuple[str, str]:
    return anchor, anchor + "\n" + code


def instrument(target: Path, *edits: tuple[str, str]) -> None:
    text = (MAIN / target.name).read_text()
    for anchor, replacement in (after("#include <Defn.h>", '#include "trace.h"'), *edits):
        if text.count(anchor) != 1:
            raise ValueError(f"Expected exactly one {anchor!r} in {target.name}")
        text = text.replace(anchor, replacement)
    target.write_text(text)


def build_trace(build: Path, tmp: Path) -> None:
    if not (build / "lib/libR.so").is_file():
        raise ValueError("Use a completed --enable-R-shlib build")
    shutil.copy(HERE / "trace.h", tmp)
    shutil.copy(HERE / "trace.c", tmp)
    instrument(tmp / "apply.c",
        before("        int width = R_thread_width();",
               "        map_trace->start = R_live_time();"),
        before("    R_xlen_t i = 0;\n    for(;; i++)",
               "    if (map) runner_trace.loop = R_live_time();"),
        before("    if (serial) {\n        end_map_streams",
               "    if (map) runner_trace.done = R_live_time();"))
    instrument(tmp / "live.c",
        before("    SEXP call = job->call;", "    runner_trace.invoke = R_live_time();"),
        before("    if (job->heap) R_live_finish_job(job);",
               "    runner_trace.retire = R_live_time();"),
        after("    if (job->heap) R_live_finish_job(job);",
              "    runner_trace.retired = R_live_time();"))
    instrument(tmp / "threads.c",
        after("        R_thread_prepare_exit = shutdown_pool;", "        atexit(trace_report);"),
        after("    RTMapCall *caller = data;", "    map_trace->setup = R_live_time();"),
        before("    RLiveSeed seed = R_live_reserve_rng();",
               "    map_trace->rng = R_live_time();"),
        after("    RLiveSeed seed = R_live_reserve_rng();",
              "    map_trace->submit = R_live_time();"),
        before("    queue_map_locked(map);\n    while", "    map_trace->queue = R_live_time();"),
        after("        if (at >= map->length) continue;",
              "        runner_trace.admit = R_live_time();\n"
              "        if (!map_trace->runners++) map_trace->first = runner_trace.admit;"),
        before("    if (!task->stacks) task->stacks = R_live_new_stacks(worker->index);",
               "    runner_trace.execute = R_live_time();"),
        after("    handoff_locked(task, outcome);",
              "    runner_trace.handoff = R_live_time();\n"
              "    map_trace->last = runner_trace;"),
        before("    R_live_map_finish(&map->cursor);",
               "    map_trace->returned = R_live_time();"),
        after("    SEXP result = PROTECT(R_ExecWithCleanup(run_map, &map, release_map, &map));\n"
              "    R_live_service();", "    trace_finish(n, R_live_time());"))
    subprocess.run(["make", "-C", build / "src/main", "-f", HERE / "trace.mk",
                    f"source={MAIN}", f"scratch={tmp}", "trace"], check=True)


def calls(report: str) -> Iterator[tuple[str, str, str]]:
    for row in csv.DictReader(report.splitlines()):
        phase = row["phase"]
        if phase in ("idle", "warm", "burst"):
            yield row["workload"], "warmup", row["inputs"]
        for _ in range(int(row["calls"])):
            yield row["workload"], phase, row["inputs"]


def measure(build: Path, tmp: Path, width: int, out: Path) -> None:
    path = tmp / f"trace-{width}.csv"
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1",
               R_LD_LIBRARY_PATH=f"{tmp}:{build}/lib", R_MAP_TRACE=str(path))
    report = subprocess.check_output([build / "bin/Rscript", "--vanilla",
        TESTS / "map-benchmark.R", str(width), "quick", "identity", "increment"],
        env=env, text=True)
    groups = defaultdict(list)
    with path.open() as data, (out / f"calls-{width}.csv").open("w") as stream:
        reader = csv.reader(data)
        fields = next(reader)[2:]
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["workload", "phase", "inputs", "runners", *fields])
        for row, (name, phase, n) in zip(reader, calls(report), strict=True):
            inputs, runners, *values = row
            assert inputs == n and 1 <= int(runners) <= width
            writer.writerow([name, phase, *row])
            times = list(map(float, values))
            # Each of the 16 durations is rounded separately to a nanosecond.
            assert min(times) >= 0 and abs(sum(times[:-1]) - times[-1]) < 0.01
            groups[name, phase, runners].append(times)
    with (out / f"medians-{width}.csv").open("w") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(["workload", "phase", "runners", "calls", *fields])
        for group, rows in sorted(groups.items()):
            writer.writerow([*group, len(rows), *(f"{median(v):.3f}" for v in zip(*rows))])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--widths", type=int, nargs="+", choices=range(2, 9), default=[2, 5])
    args = parser.parse_args()
    build = args.build.resolve()
    args.output.mkdir(parents=True)
    with TemporaryDirectory() as scratch:
        build_trace(build, Path(scratch))
        for width in args.widths:
            measure(build, Path(scratch), width, args.output)
