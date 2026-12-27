"""Repeat the four paired timing series using three Linux R build directories."""
from argparse import ArgumentParser
import csv
import os
from pathlib import Path
import resource
import subprocess
from time import monotonic

from verify import ROOT, SERIES, timing


def usage(cpus: list[int]) -> float:
    ticks = 0
    for line in Path("/proc/stat").read_text().splitlines():
        cpu, *fields = line.split()
        if cpu.startswith("cpu") and cpu[3:].isdigit() and int(cpu[3:]) in cpus:
            user, nice, system, _, _, irq, softirq, steal = map(int, fields[:8])
            ticks += user + nice + system + irq + softirq + steal
    child = resource.getrusage(resource.RUSAGE_CHILDREN)
    return ticks / os.sysconf("SC_CLK_TCK") - child.ru_utime - child.ru_stime


def run(homes: dict[str, Path], out: Path) -> None:
    cpus = sorted(os.sched_getaffinity(0))
    assert len(cpus) == 3
    out.mkdir()
    for series, (rounds, reference, comparison) in SERIES.items():
        folder = out / series
        folder.mkdir()
        selected = cpus if comparison[1] else cpus[:1]
        with (folder / "pairs.csv").open("x") as stream:
            writer = csv.writer(stream, lineterminator="\n")
            writer.writerow(["round", "order", "stage", "width", "external_pinned_cpus", "dll",
                             "name", "n", "cpu_ns", "elapsed_ns", "gc_ms", "lookups"])
            for r in range(1, rounds + 1):
                stages = [reference, comparison]
                if r % 2 == 0:
                    stages.reverse()
                for order, (stage, width) in enumerate(stages, 1):
                    label = "control" if series == "active" else stage
                    home = homes[label]
                    dll = (home / "lib/libR.so").resolve(strict=True)
                    env = dict(os.environ, EXPECTED_LIBR=str(dll),
                               R_LD_LIBRARY_PATH=str(dll.parent), TMPDIR=str(folder),
                               R_PROFILE_USER="/dev/null", R_ENVIRON_USER="/dev/null",
                               OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1")
                    cmd = ["taskset", "-c", ",".join(map(str, selected)),
                           home / "bin/Rscript", "--vanilla", ROOT / "public.R",
                           str(width), "TRUE" if r % 4 in (2, 3) else "FALSE"]
                    before = usage(selected)
                    start = monotonic()
                    report = subprocess.check_output(cmd, cwd=folder, env=env, text=True, timeout=90)
                    duration = monotonic() - start
                    other = round((usage(selected) - before) / duration, 3)
                    for row in csv.DictReader(report.splitlines()):
                        writer.writerow([r, order, stage, width, other, label + "/libR.so", *row.values()])
    rows = timing(out)
    with (out / "summary.csv").open("x") as stream:
        writer = csv.DictWriter(stream, fieldnames=list(rows[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


if __name__ == "__main__":
    parser = ArgumentParser()
    for key in ("stock", "control", "finish", "out"):
        parser.add_argument(key, type=Path)
    args = parser.parse_args()
    run({key: getattr(args, key).resolve() for key in ("stock", "control", "finish")}, args.out.resolve())
