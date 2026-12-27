"""Report Linux CPU accounting after bursts of 40 R calls."""
import argparse
import csv
import os
import subprocess
from collections import defaultdict
from pathlib import Path
from statistics import median

BUILDS = ("stock", "baseline", "previous", "candidate")
WORKLOADS = ("identity", "increment", "future")
PHASES = ("burst", "quiet", "control", "restart")
CLOCKS = ("wall", "process", "session")
FIELDS = [f"{phase}_{clock}_ns" for phase in PHASES for clock in CLOCKS]
Group = tuple[str, int, str, str]
Timing = tuple[int, int, int]


def compile_probe(output: Path, stock: Path) -> Path:
    exe = output / "idle"
    subprocess.run(
        ["gcc", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
         f"-I{stock}/include", Path(__file__).with_name("idle.c"),
         f"-L{stock}/lib", f"-Wl,-rpath-link,{stock}/lib", "-lR", "-o", exe],
        env=dict(os.environ, TMPDIR=str(output)), check=True,
    )
    return exe


def measure(exe: Path, home: Path, width: int, samples: int) -> list[list[str]]:
    assert (home / "lib/libR.so").is_file()
    env = dict(os.environ, R_HOME=str(home), LD_LIBRARY_PATH=str(home / "lib"),
               OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1",
               TMPDIR=str(exe.parent), R_PROFILE_USER="/dev/null", R_ENVIRON_USER="/dev/null")
    result = subprocess.run([exe, str(width), str(samples)], env=env, text=True,
                            stdin=subprocess.DEVNULL, capture_output=True)
    assert result.returncode == 0 and not result.stderr, (home, width, result.stderr, result.stdout)
    rows = list(csv.reader(result.stdout.splitlines()))
    assert [(x[0], int(x[1])) for x in rows] == [
        (work, i) for work in WORKLOADS for i in range(1, samples + 1)
    ]
    return rows


def intervals(raw: list[str]) -> dict[str, Timing]:
    readings = list(map(int, raw))
    assert len(readings) == len(FIELDS) and min(readings) > 0
    result = {phase: (readings[i], readings[i + 1], readings[i + 2])
              for phase, i in zip(PHASES, range(0, len(readings), 3))}
    burst, quiet, control, _ = result.values()
    assert min(quiet[0], control[0]) >= 50_000_000
    result["quiet_minus_control"] = tuple(a - b for a, b in zip(quiet, control))
    result["burst_through_control"] = tuple(sum(t) for t in zip(burst, quiet, control))
    return result


def summarize(path: Path, groups: dict[Group, list[Timing]]) -> None:
    with path.open("x") as f:
        rows = csv.writer(f, lineterminator="\n")
        rows.writerow(["build", "width", "workload", "phase", "samples", "wall_us",
                       "process_us", "process_mad_us", "process_p10_us", "process_p90_us",
                       "session_us", "process_minus_session_us"])
        for key, values in groups.items():
            wall, cpu, session = zip(*values)
            ordered = sorted(cpu)
            n = len(values)
            center = median(cpu)
            stats = [median(wall), center, median(abs(x - center) for x in cpu),
                     ordered[round((n - 1) * 0.1)], ordered[round((n - 1) * 0.9)],
                     median(session), median(c - s for c, s in zip(cpu, session))]
            rows.writerow([*key, n, *(v / 1000 for v in stats)])


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    for label in BUILDS:
        parser.add_argument(label, type=Path)
    parser.add_argument("--smoke", action="store_true")
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir()
    homes = {label: getattr(args, label).resolve() for label in BUILDS}
    exe = compile_probe(output, homes["stock"])
    rounds, samples = (1, 1) if args.smoke else (6, 9)
    schedule = [(label, width) for width in (0, 2, 5) for label in BUILDS
                if label != "stock" or width == 0]
    groups: dict[Group, list[Timing]] = defaultdict(list)
    with (output / "raw.csv").open("x") as f:
        rows = csv.writer(f, lineterminator="\n")
        rows.writerow(["round", "build", "width", "workload", "sample", *FIELDS])
        for batch in range(1, rounds + 1):
            for label, width in schedule:
                data = measure(exe, homes[label], width, samples)
                for work, sample, *raw in data:
                    for phase, timing in intervals(raw).items():
                        groups[label, width, work, phase].append(timing)
                    rows.writerow([batch, label, width, work, sample, *raw])
                f.flush()
            schedule.reverse()
            print(f"Completed round {batch} of {rounds}", flush=True)
    assert len(groups) == len(schedule) * len(WORKLOADS) * (len(PHASES) + 2)
    assert all(len(values) == rounds * samples for values in groups.values())
    summarize(output / "summary.csv", groups)


if __name__ == "__main__":
    main()
