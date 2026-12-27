"""Compare two libR builds in fresh processes, alternating within each pair."""
from argparse import ArgumentParser
from collections import defaultdict
import csv
import os
from pathlib import Path
from statistics import median
import subprocess
from verify import identify

here = Path(__file__).resolve().parent
home = here.parent / "selected"


def launch(out: Path, lib: Path, width: int, reps: int) -> list[dict]:
    env = dict(os.environ, TMPDIR=str(out), EXPECTED_LIBR=str(lib),
               R_LD_LIBRARY_PATH=f"{lib.parent}:{home}/lib:/usr/local/lib",
               R_PROFILE_USER="/dev/null", R_ENVIRON_USER="/dev/null",
               OPENBLAS_NUM_THREADS="1", OMP_NUM_THREADS="1")
    cmd = [home / "bin/Rscript", "--vanilla", here / "window.R", str(width), str(reps)]
    run = subprocess.run(cmd, cwd=out, env=env, stdout=subprocess.PIPE, text=True, check=True)
    rows = list(csv.DictReader(run.stdout.splitlines()))
    assert len(rows) == 2 * 7 * reps
    return rows


def summarize(out: Path, data: dict, rounds: int) -> None:
    with (out / "summary.csv").open("x") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["width", "work", "gap", "metric", "control_us", "trial_us",
                    "paired_delta_us", "paired_ratio", "trial_lower", "pairs"])
        for key, groups in data.items():
            a, b = [[median(groups[i, name]) for i in range(1, rounds + 1)]
                    for name in ("control", "trial")]
            diff = [y - x for x, y in zip(a, b)]
            ratio = median(y / x for x, y in zip(a, b)) if min(a) > 0 else ""
            w.writerow([*key, median(a), median(b), median(diff), ratio,
                        sum(d < 0 for d in diff), rounds])


def main() -> None:
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("output")
    parser.add_argument("control", type=Path)
    parser.add_argument("trial", type=Path)
    parser.add_argument("--smoke", action="store_true")
    args = parser.parse_args()
    out = here / args.output
    assert out.resolve().parent == here and os.sched_getaffinity(0) == set(range(6))
    builds = [(s, (getattr(args, s) / "libR.so").resolve(strict=True))
              for s in ("control", "trial")]
    identities = [identify(role, lib) for role, lib in builds]
    out.mkdir()
    with (out / "identity.csv").open("x") as f:
        writer = csv.DictWriter(f, fieldnames=list(identities[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(identities)
    subprocess.run(["gcc", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror", "-fPIC",
                    "-shared", f"-I{home}/include", here / "probe.c", "-o", out / "probe.so"],
                   check=True, env=dict(os.environ, TMPDIR=str(out)))
    rounds, reps = (1, 1) if args.smoke else (6, 21)
    data = defaultdict(lambda: defaultdict(list))
    with (out / "raw.csv").open("x") as f:
        w = None
        for i in range(1, rounds + 1):
            step = 1 if i % 2 else -1
            for width in (2, 5)[::step]:
                for name, lib in builds[::step]:
                    print(i, width, name, flush=True)
                    for row in launch(out, lib, width, reps):
                        raw = dict(round=i, width=width, build=name, lib=f"{lib.parent.name}/libR.so", **row)
                        if w is None:
                            w = csv.DictWriter(f, fieldnames=list(raw), lineterminator="\n")
                            w.writeheader()
                        w.writerow(raw)
                        row["extra_cpu_us"] = float(row["quiet_cpu_us"]) - float(row["idle_cpu_us"])
                        for metric, x in row.items():
                            if metric.endswith("_us"):
                                data[width, row["work"], row["gap"], metric][i, name].append(float(x))
                    f.flush()
    assert [identify(role, lib) for role, lib in builds] == identities
    summarize(out, data, rounds)


if __name__ == "__main__":
    main()
