"""Report paired speedups from the four run-shared.py series in the timing study."""

import argparse
import csv
import sys
from collections import defaultdict
from pathlib import Path
from statistics import median

PHASES = ("first", "idle", "warm", "burst", "drop", "keep")
ROUNDS = 6
Key = tuple[str, int, str]  # workload, width, phase
Series = dict[Key, tuple[list[float], list[float]]]


def process(
    folder: Path, build: str, width: int, n: int
) -> dict[tuple[str, str], float]:
    path = folder / f"{build}-w{width}-{n}.csv"
    samples = defaultdict(list)
    with path.open() as handle:
        for row in csv.DictReader(handle):
            assert int(row["width"]) == width, path
            samples[row["workload"], row["phase"]].append(float(row["us_per_call"]))
    return {key: median(values) for key, values in samples.items()}


def ratios(folder: Path) -> Series:
    # Compare each process to the earlier build and to its own serial
    # control within the same round, before pooling any measurements.
    result = defaultdict(lambda: ([], []))
    for n in range(1, ROUNDS + 1):
        direct = process(folder, "candidate", 0, n)
        for width in (1, 2, 5):
            reference = process(folder, "baseline", width, n)
            current = process(folder, "candidate", width, n)
            assert direct.keys() == reference.keys() == current.keys()
            for (work, phase), elapsed in current.items():
                earlier, serial = result[work, width, phase]
                earlier.append(reference[work, phase] / elapsed)
                serial.append(direct[work, phase] / elapsed)
    return result


def summarize(name: str, values: list[float]) -> dict[str, float]:
    # The runner reverses process order on even rounds in both series.
    center = median(values)
    return {
        f"{name}_median": round(center, 6),
        f"{name}_mad": round(median(abs(x - center) for x in values), 6),
        f"{name}_faster": sum(x > 1 for x in values),
        f"{name}_ref_first": round(median(values[::2]), 6),
        f"{name}_ref_last": round(median(values[1::2]), 6),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "output",
        type=Path,
        help="directory with maps, other, previous and previous-ops",
    )
    root = parser.parse_args().output
    rows = []
    for first, second in (("maps", "previous"), ("other", "previous-ops")):
        baseline, previous = ratios(root / first), ratios(root / second)
        assert baseline.keys() == previous.keys()
        for (work, width, phase), (old, serial) in baseline.items():
            prev, control = previous[work, width, phase]
            assert len(old) == len(prev) == ROUNDS
            rows.append(
                dict(
                    workload=work,
                    phase=phase,
                    width=width,
                    pairs=len(old),
                    **summarize("baseline", old),
                    **summarize("previous", prev),
                    direct_pairs=len(serial) + len(control),
                    **summarize("direct", serial + control),
                )
            )
    rows.sort(key=lambda r: (r["workload"], r["width"], PHASES.index(r["phase"])))
    writer = csv.DictWriter(sys.stdout, fieldnames=list(rows[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)


if __name__ == "__main__":
    main()
