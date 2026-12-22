"""Compare the serial script's five kernels in equal-size parallel calls."""
import argparse
import csv
import io
import os
from pathlib import Path
from statistics import median
import subprocess


def executable(root: Path, mode: str) -> tuple[Path, dict[str, str]]:
    build = mode if mode in ("original", "atomic") else "switch"
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1",
               TZ="UTC", R_REFCOUNT_STUDY=mode if build == "switch" else "auto")
    return root / build / "bin/Rscript", env


def main() -> None:
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("builds", type=Path)
    root = cli.parse_args().builds.resolve()
    script = Path(__file__).resolve().with_name("split.R")
    expected: dict[str, str] = {}
    order = ("original", "atomic", "off", "on")
    with (root / "split.csv").open("w") as table:
        writer = csv.writer(table, lineterminator="\n")
        writer.writerow(["block", "mode", "width", "name", "n", "result"] +
                        [f"ms.{i+1}" for i in range(5)])
        for block, modes in enumerate((order, order[::-1]) * 2, 1):
            for width in (range(6) if block % 2 else reversed(range(6))):
                for mode in modes:
                    rscript, env = executable(root, mode)
                    output = subprocess.check_output(
                        ["taskset", "-c", "0-5", rscript,
                         "--vanilla", script, str(width)], text=True, env=env)
                    rows = list(csv.DictReader(io.StringIO(output)))
                    assert len(rows) == 25
                    medians = []
                    for name in dict.fromkeys(r["name"] for r in rows):
                        group = [r for r in rows if r["name"] == name]
                        answer = expected.setdefault(name, group[0]["result"])
                        assert len(group) == 5 and all(r["result"] == answer for r in group)
                        ms = [float(r["ms"]) for r in group]
                        writer.writerow([block, mode, width, name, group[0]["n"], answer] + ms)
                        medians.append(round(median(ms), 2))
                    table.flush()
                    print(block, width, mode, medians, flush=True)

    with (root / "vectors.csv").open("w") as table:
        writer = csv.writer(table, lineterminator="\n")
        writer.writerow(["mode", "n"] + [f"ms.{i+1}" for i in range(12)])
        order = ("original", "atomic", "on", "off")
        for mode in (order + order[::-1]) * 2:
            rscript, env = executable(root, mode)
            output = subprocess.check_output(
                ["taskset", "-c", "0-5", rscript, "--vanilla", script.with_name("vectors.R"),
                 script, mode], text=True, env=env)
            writer.writerows(csv.reader(io.StringIO(output)))


if __name__ == "__main__":
    main()
