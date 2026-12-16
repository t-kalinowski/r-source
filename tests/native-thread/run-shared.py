"""Time the same fixed work on pristine R and the direct pool."""

import argparse
import csv
import os
from pathlib import Path
from statistics import median
import subprocess


def measure(executable: Path, width: int, directory: Path) -> list[dict[str, str]]:
    script = Path(__file__).with_name("shared-benchmark.R")
    path = directory / f"w{width}.csv"
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1")
    with path.open("w") as output:
        subprocess.run([executable, "--vanilla", script, str(width)], stdout=output,
                       env=env, check=True)
    with path.open() as handle:
        return list(csv.DictReader(handle))


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stock", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    for width in (0, 1, 2, 4, 6, 8):
        rows = measure(args.candidate if width else args.stock, width, args.output)
        print(f"width {width} (0 uses stock R)", flush=True)
        for key in dict.fromkeys(row["workload"] for row in rows):
            times = [float(row["elapsed_ms"]) for row in rows if row["workload"] == key]
            assert len(times) == 5
            print(f"  {key:18} {median(times):8.2f} ms")


if __name__ == "__main__":
    main()
