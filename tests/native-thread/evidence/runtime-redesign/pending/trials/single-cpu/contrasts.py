"""Recompute the four-library contrasts after operations/verify.py verifies the samples."""
from argparse import ArgumentParser
from collections import defaultdict
import csv
from io import StringIO
from pathlib import Path
from statistics import median


def read(path: Path) -> list[dict]:
    with path.open() as stream:
        return list(csv.DictReader(stream))


def compare(folder: Path, write: bool) -> None:
    rows = read(folder / "processes.csv")
    affinity = rows[0]["affinity"]
    assert affinity in ("3", "0 1 2 3 4 5")
    names = tuple(dict.fromkeys(r["name"] for r in rows))
    assert names in (("control", "adaptive", "skip", "both"),
                     ("control", "skip", "both", "selector"))
    pairs = [(names[0], name) for name in names[1:]]
    pairs.extend((ref, names[-1]) for ref in names[1:-1])
    widths = {2} if affinity == "3" else {0, 2, 5}
    assert {int(r["width"]) for r in rows} == widths
    order, groups = {}, defaultdict(dict)
    for row in rows:
        r, width, name = int(row["round"]), int(row["width"]), row["name"]
        key = r, width, name
        assert key not in order and row["affinity"] == affinity
        order[key] = int(row["order"])
        for field in ("voluntary", "involuntary"):
            count = int(row[field])
            assert count >= 0
            groups["process", "all", width, field][r, name] = count
    rounds = range(1, 1 + max(r for r, _, _ in order))
    assert len(rounds) % 2 == 0
    assert len(rows) == len(rounds) * len(widths) * len(names)
    for row in read(folder / "paired.csv"):
        r, width, trial = int(row["round"]), int(row["width"]), row["trial"]
        assert trial in names[1:]
        assert (order[r, width, "control"] < order[r, width, trial]) == bool(int(row["control_first"]))
        for key, label in (("us", "wall_us"), ("cpu", "cpu_us")):
            g = groups[row["case"], row["phase"], width, label]
            base = float(row["control_" + key])
            assert g.setdefault((r, "control"), base) == base and (r, trial) not in g
            g[r, trial] = float(row["trial_" + key])

    records = []
    for (case, phase, width, metric), data in groups.items():
        assert len(data) == len(rounds) * len(names)
        for ref, trial in pairs:
            base = [data[r, ref] for r in rounds]
            new = [data[r, trial] for r in rounds]
            first = [order[r, width, ref] < order[r, width, trial] for r in rounds]
            assert sum(first) * 2 == len(rounds)
            delta = [b - a for a, b in zip(base, new, strict=True)]
            record = dict(case=case, width=width, phase=phase, metric=metric, rounds=len(rounds),
                          reference=ref, trial=trial, reference_value=median(base), trial_value=median(new),
                          change=median(delta), lower=sum(x < 0 for x in delta),
                          ratio=None, mad=None, reference_first=None, trial_first=None)
            # Short calls may take less than a clock tick of CPU time.
            if all(base):
                ratios = [b / a for a, b in zip(base, new, strict=True)]
                mid = median(ratios)
                record.update(ratio=mid, mad=median(abs(x - mid) for x in ratios),
                              reference_first=median(x for x, f in zip(ratios, first, strict=True) if f),
                              trial_first=median(x for x, f in zip(ratios, first, strict=True) if not f))
            records.append(record)

    out = StringIO()
    writer = csv.DictWriter(out, fieldnames=list(records[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(records)
    path = folder / "contrasts.csv"
    if write:
        with path.open("xb") as stream:
            stream.write(out.getvalue().encode())
    assert path.read_bytes() == out.getvalue().encode()
    print(folder.name, len(rows), "sessions,", len(records), "comparisons verified")


if __name__ == "__main__":
    parser = ArgumentParser()
    parser.add_argument("folder", type=Path)
    parser.add_argument("--write", action="store_true")
    args = parser.parse_args()
    compare(args.folder, args.write)
