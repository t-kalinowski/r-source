"""Time one process at a time, using complete pairs of forward and reverse orders."""
import argparse
import csv
import hashlib
import os
from pathlib import Path
from statistics import median
import subprocess
from datetime import datetime

STUDY = Path(__file__).resolve().parent
LANES = ("serial", "5", "1", "2", "3", "4", "caller")
ORDERS = [("original", "atomic", "auto", "off", "on"),
          ("off", "on", "atomic", "original", "auto"),
          ("auto", "on", "off", "original", "atomic")]


def run(builds: Path, block: int, lane: str, position: int, mode: str,
        diagnostic: bool) -> list[dict[str, str]]:
    name = "counted" if diagnostic else mode if mode in ("original", "atomic") else "switch"
    home = builds / name
    label = f"{block}-{lane}-{position}-{mode}"
    dest = builds / ("counts" if diagnostic else "times")
    dest.mkdir(exist_ok=True)
    path = dest / (label + ".csv")
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1", TZ="UTC",
               R_REFCOUNT_STUDY=mode if name in ("switch", "counted") else "auto",
               STUDY_COUNTS=str(builds / "read-counts.so") if diagnostic else "")
    reps = 3 if diagnostic else 5
    cmd = ["taskset", "-c", "0-5", home / "bin/Rscript", "--vanilla",
           STUDY / "measure.R", builds / "original-src", lane, str(reps), path, home]
    subprocess.run(cmd, env=env, check=True)
    digest = hashlib.sha256(Path(f"{path}.answers").read_bytes()).hexdigest()
    with path.open() as f:
        rows = list(csv.DictReader(f))
    assert len(rows) == reps * (7 if lane in ("serial", "caller") else 8)
    return [dict(block=str(block), lane=lane, position=str(position), mode=mode,
                 answers=digest, **row) for row in rows]


def main() -> None:
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("builds", type=Path)
    cli.add_argument("--counts", action="store_true")
    args = cli.parse_args()
    dest = args.builds.resolve()
    modes = [("on", "auto")] if args.counts else [
        order for pair in ORDERS for order in (pair, pair[::-1])]
    digest = None
    writer = None
    with (dest / ("counts.csv" if args.counts else "times.csv")).open("w") as table:
        for i, order in enumerate(modes):
            for lane in (LANES if i % 2 == 0 else LANES[::-1]):
                for position, mode in enumerate(order, start=1):
                    rows = run(dest, i + 1, lane, position, mode, args.counts)
                    if not writer:
                        digest = rows[0]["answers"]
                        writer = csv.DictWriter(table, list(rows[0]), lineterminator="\n")
                        writer.writeheader()
                    assert rows[0]["answers"] == digest
                    writer.writerows(rows)
                    table.flush()
                    key = "worker_inc" if args.counts else "ms"
                    values = [round(median(float(r[key]) for r in rows if r["name"] == job), 3)
                              for job in dict.fromkeys(r["name"] for r in rows)]
                    print(datetime.now().strftime("%T"), i + 1, lane, mode, values, flush=True)


if __name__ == "__main__":
    main()
