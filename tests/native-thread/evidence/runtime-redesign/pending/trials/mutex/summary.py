"""Pair each adaptive run with its ordinary controls in the same round."""
from collections import defaultdict
import csv
from pathlib import Path
from statistics import median
import sys


def summarize(path: Path) -> list[dict]:
    groups = defaultdict(dict)
    with path.open() as stream:
        for row in csv.DictReader(stream):
            key = tuple(row[k] for k in ("cpus", "workers", "case", "phase", "metric"))
            for ref in ("control", "placed") if row["placed"] else ("control",):
                pairs = groups[key + (ref,)]
                i = int(row["round"])
                assert i not in pairs
                pairs[i] = float(row[ref]), float(row["adaptive"])

    result = []
    for (cpus, workers, case, phase, metric, ref), pairs in groups.items():
        assert pairs.keys() == set(range(1, 7))
        a, b = zip(*pairs.values())
        ratios = [y / x for x, y in pairs.values()]
        center = median(ratios)
        result.append(dict(cpus=cpus, workers=workers, case=case, phase=phase,
                           metric=metric, reference=ref, ordinary=median(a),
                           adaptive=median(b), ratio=center,
                           mad=median(abs(x - center) for x in ratios),
                           lower=sum(x < 1 for x in ratios)))
    return result


if __name__ == "__main__":
    rows = summarize(Path(__file__).with_name("rounds.csv"))
    writer = csv.DictWriter(sys.stdout, list(rows[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
