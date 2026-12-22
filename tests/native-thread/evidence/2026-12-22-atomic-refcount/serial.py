"""Repeat the existing single-core pre-pool study in both run orders."""
import argparse
import csv
import io
import os
from pathlib import Path
from statistics import median
import subprocess


def main() -> None:
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("builds", type=Path)
    root = cli.parse_args().builds.resolve()
    script = root / "original-src/tests/native-thread/baseline.R"
    order = ("original", "atomic", "auto", "off", "on")
    expected: dict[str, str] = {}
    with (root / "serial.csv").open("w") as table:
        writer = csv.writer(table, lineterminator="\n")
        writer.writerow(["block", "mode", "name", "result"] + [f"ms.{i+1}" for i in range(7)])
        for block, modes in enumerate((order, order[::-1]), 1):
            for mode in modes:
                build = mode if mode in ("original", "atomic") else "switch"
                env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1",
                           TZ="UTC", R_REFCOUNT_STUDY=mode if build == "switch" else "auto")
                output = subprocess.check_output(
                    ["taskset", "-c", "3", root / build / "bin/Rscript", "--vanilla", script],
                    text=True, env=env)
                rows = list(csv.DictReader(io.StringIO(output.split("\n# Session", 1)[0])))
                assert len(rows) == 35
                medians = []
                for case in dict.fromkeys(r["workload"] for r in rows):
                    group = [r for r in rows if r["workload"] == case]
                    answer = expected.setdefault(case, group[0]["result"])
                    assert len(group) == 7 and all(r["result"] == answer for r in group)
                    ms = [round(1000 * float(r["elapsed"])) for r in group]
                    writer.writerow([block, mode, case, answer] + ms)
                    medians.append(median(ms))
                table.flush()
                print(block, mode, medians, flush=True)


if __name__ == "__main__":
    main()
