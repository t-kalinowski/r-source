"""Time parsed literal calls in fresh embedded R processes."""
from argparse import ArgumentParser
from collections import Counter, defaultdict
import csv
from pathlib import Path
import os
from statistics import median
from subprocess import run, DEVNULL

here = Path(__file__).resolve().parent
parser = ArgumentParser(description=__doc__)
parser.add_argument("output", type=Path)
labels = ("stock", "baseline", "previous", "candidate")
for label in labels:
    parser.add_argument(label, type=Path)
parser.add_argument("--smoke", action="store_true")
args = parser.parse_args()
args.output.mkdir()
mode = "smoke" if args.smoke else "full"
schedule = [(label, width) for width in [0, 1, 2, 5] for label in labels
            if label != "stock" or width == 0]
expected = dict(clock=101, first=1, idle=5, warm=21, burst=7, drop=1, keep=1)
continuous = 256 if args.smoke else 50000
calls_per_sample = dict(burst=40, drop=continuous, keep=continuous)
if args.smoke:
    expected.update(idle=1, warm=3, burst=1)

groups: dict[tuple[str, int, str], list[float]] = defaultdict(list)
with (args.output / "raw.csv").open("x") as f:
    rows = csv.writer(f, lineterminator="\n")
    rows.writerow(["round", "build", "width", "phase", "sample", "calls", "elapsed_ns", "us_per_call"])
    for batch in range(1, 2 if args.smoke else 7):
        for label, width in schedule:
            home = getattr(args, label).resolve()
            assert (home / "lib/libR.so").is_file()
            env = dict(os.environ, R_HOME=str(home), LD_LIBRARY_PATH=str(home / "lib"),
                       OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1",
                       R_PROFILE_USER="/dev/null", R_ENVIRON_USER="/dev/null",
                       TMPDIR=str(args.output.resolve()))
            result = run([here / "literal", str(width), label, mode], env=env,
                         stdin=DEVNULL, text=True, capture_output=True)
            assert result.returncode == 0 and not result.stderr, (label, width, result.stderr, result.stdout)
            counts: Counter[str] = Counter()
            for phase, sample, calls, elapsed in csv.reader(result.stdout.splitlines()):
                counts[phase] += 1
                assert counts[phase] == int(sample) and int(elapsed) > 0
                assert int(calls) == calls_per_sample.get(phase, 1)
                us = int(elapsed) / 1000 / int(calls)
                rows.writerow([batch, label, width, phase, sample, calls, elapsed, us])
                groups[label, width, phase].append(us)
            assert counts == expected, (label, width, counts)
            f.flush()
        schedule.reverse()
        print(f"Completed {mode} round {batch}", flush=True)
with (args.output / "summary.csv").open("x") as f:
    rows = csv.writer(f, lineterminator="\n")
    rows.writerow(["build", "width", "phase", "samples", "median_us", "mad_us"])
    for key, values in groups.items():
        center = median(values)
        mad = median(abs(x - center) for x in values)
        rows.writerow([*key, len(values), round(center, 6), round(mad, 6)])
