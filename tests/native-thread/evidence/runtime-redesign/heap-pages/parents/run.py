"""Run queued parents and a separate overlap probe in alternating process order."""
import argparse
import csv
from pathlib import Path
import os
from statistics import median
import subprocess

script = Path(__file__).with_name("parents.R")
parser = argparse.ArgumentParser()
parser.add_argument("directory", type=Path)
parser.add_argument("builds", nargs="+", type=Path, help="build directories, candidate last")
parser.add_argument("--parents", type=int, default=1000)
parser.add_argument("--rounds", type=int, default=6)
args = parser.parse_args()
builds = {b.name: b.resolve() / "bin/Rscript" for b in args.builds}
assert len(builds) == len(args.builds) and all(b.is_file() for b in builds.values())
out = args.directory.resolve()
out.mkdir()
env = dict(os.environ, R_ENVIRON_USER="/dev/null", R_PROFILE_USER="/dev/null",
           OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1", TMPDIR=str(out))
assert "R_LD_LIBRARY_PATH" not in env
modes = ("queue","overlap")
order = [(mode, name) for mode in modes for name in builds]
observations = {mode: [] for mode in modes}
for run in range(1, args.rounds + 1):
    for i, (mode, name) in enumerate(order, 1):
        stem = out / f"{run}-{i}-{name}-{mode}"
        with stem.with_suffix(".csv").open("x") as stdout, stem.with_suffix(".log").open("x") as stderr:
            subprocess.run([builds[name], "--vanilla", script, mode, str(args.parents)],
                           cwd=out, env=env, stdout=stdout, stderr=stderr, check=True)
        with stem.with_suffix(".csv").open() as f:
            row, = csv.DictReader(f)
        assert int(row["parents"]) == args.parents
        observations[mode].append(dict(round=run, order=i, build=name, **row))
    order.reverse()

for mode, rows in observations.items():
    with (out / f"{mode}.csv").open("x") as f:
        write = csv.DictWriter(f, fieldnames=rows[0], lineterminator="\n")
        write.writeheader()
        write.writerows(rows)
    print(mode, "medians and ranges")
    measures = list(rows[0])[4:]
    for name in builds:
        values = [row for row in rows if row["build"] == name]
        assert len(values) == args.rounds
        for measure in measures:
            series = [float(row[measure]) for row in values]
            print(f"{name} {measure} {median(series):.3f} [{min(series):.3f}, {max(series):.3f}]")

drain = {name: [float(row["drain_ms"]) for row in observations["queue"] if row["build"] == name]
         for name in builds}
last = args.builds[-1].name
for name in list(builds)[:-1]:
    ratios = [a / b for a, b in zip(drain[last], drain[name], strict=True)]
    print(f"{last}/{name} median paired drain ratio {median(ratios):.3f}, "
          f"{sum(r < 1 for r in ratios)}/{len(ratios)} shorter")
