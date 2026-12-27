"""Recompute matched public workload measurements using only the exported CSVs."""
from collections import defaultdict
import csv
from datetime import datetime
from itertools import product
from math import isclose, isfinite
from pathlib import Path, PurePosixPath
from statistics import median
import sys

# In map-benchmark.R order. Each entry gives inputs, drop calls, keep calls.
COUNTS = {
    "identity": (2, 50000, 50000), "increment": (200, 2000, 2000),
    "balanced": (40, 12, 12), "uneven": (40, 12, 12), "native": (40, 12, 12),
    "distinct": (2000, 100, 25), "named": (200, 20, 20), "vector": (1, 12, 12),
    "temporary": (20, 12, 12), "future": (1, 10000, 10000), "batch": (128, 100, 100),
    "write_scalar": (8, 12, 12), "write_list": (8, 12, 12), "interpreted": (4, 24, 24),
    "ordinary": (4, 24, 24), "tagged": (4, 24, 24), "forwarded": (4, 24, 24),
    "compiled": (4, 24, 24),
}


def read(path: Path) -> list[dict]:
    with path.open() as stream:
        rows = list(csv.DictReader(stream))
    assert rows, path
    return rows


def layout(cases: list[str]) -> list[tuple]:
    """List the exact workload, phase, sample, calls and inputs for each observation."""
    result = []
    for case in cases:
        inputs, drop, keep = COUNTS[case]
        if not result and case in ("identity", "future"):
            result.append((case, "first", 1, 1, inputs))
        if case in ("identity", "increment", "future"):
            for phase, count, calls in (("idle", 5, 1), ("warm", 21, 1), ("burst", 7, 40)):
                result.extend((case, phase, i, calls, inputs) for i in range(1, count + 1))
        else:
            result.extend((case, "warm", i, 1, inputs) for i in range(1, 8))
        result.extend([(case, "drop", 1, drop, inputs), (case, "keep", 1, keep, inputs)])
    return result


def observations(path: Path, width: int, plan: list[tuple]) -> dict:
    groups = defaultdict(list)
    for row, expected in zip(read(path), plan, strict=True):
        actual = (row["workload"], row["phase"], int(row["sample"]),
                  int(row["calls"]), int(row["inputs"]))
        assert actual == expected and int(row["width"]) == width, (path, actual, expected)
        case, phase, _, calls, _ = actual
        us = float(row["us_per_call"])
        cpu, gc = (float(row[k]) * 1000 / calls for k in ("cpu_ms", "gc_ms"))
        assert all(isfinite(v) and v >= 0 for v in (us, cpu, gc)) and us > 0, path
        # R rounds both conversions to decimal independently on export.
        assert isclose(us * calls, float(row["elapsed_ms"]) * 1000, rel_tol=1e-12), path
        groups[case, phase].append((us, cpu, gc))
    return {key: tuple(map(median, zip(*values))) for key, values in groups.items()}


def index(path: Path, keys: tuple[str, ...]) -> dict:
    rows = read(path)
    by_key = {tuple(row.pop(k) for k in keys): row for row in rows}
    assert len(by_key) == len(rows), path
    return by_key


def compare(actual: dict, expected: dict, key: tuple) -> None:
    assert {k: float(v) for k, v in actual.items()} == expected, (key, actual, expected)


def verify(root: Path) -> None:
    identities = index(root / "identity.csv", ("name",))
    for row in identities.values():
        assert len(bytes.fromhex(row["text_sha256"])) == 32
    processes = read(root / "processes.csv")
    first = [p for p in processes if p["round"] == "1"]
    builds = list(dict.fromkeys(p["name"] for p in first))
    widths = list(dict.fromkeys(int(p["width"]) for p in first))
    assert len(builds) > 1 and builds[0] == "control"
    assert all((b,) in identities for b in builds) and set(widths) <= set(range(9))
    block = len(builds) * len(widths)
    count, extra = divmod(len(processes), block)
    assert count > 0 and count % 2 == 0 and extra == 0
    rounds = range(1, count + 1)
    cases = {row["workload"] for row in read(root / processes[0]["file"])}
    assert cases <= COUNTS.keys(), cases
    plan = layout([case for case in COUNTS if case in cases])
    assert {p["file"] for p in processes} == {f.name for f in root.glob("*-*-w*-*.csv")}
    library_root = PurePosixPath(first[0]["lib"]).parent.parent
    clock = [datetime.fromisoformat(p["utc"]) for p in processes]
    assert clock == sorted(set(clock))

    times, positions = {}, {}
    for i, p in enumerate(processes):
        turn, offset = divmod(i, block)
        # Read each even round backwards. Rotate once per two rounds.
        pos = block - 1 - offset if turn % 2 else offset
        w, b = divmod(pos, len(builds))
        name, width = builds[(b + turn // 2) % len(builds)], widths[w]
        key = (turn + 1, width, name)
        assert key == (int(p["round"]), int(p["width"]), p["name"]), p
        assert int(p["order"]) == offset + 1 and float(p["seconds"]) > 0, p
        assert PurePosixPath(p["lib"]) == library_root / name / "libR.so", p
        assert p["file"] == f"{turn+1}-{offset+1}-w{width}-{name}.csv", p
        times[key] = observations(root / p["file"], width, plan)
        positions[key] = offset

    labels = ("case", "width", "phase", "trial")
    pairs = index(root / "paired.csv", (*labels, "round"))
    totals = index(root / "summary.csv", labels)
    n_pairs, n_totals = len(pairs), len(totals)
    phases = {(case, phase) for case, phase, *_ in plan}
    for (case, phase), width, name in product(phases, widths, builds[1:]):
        key = (case, str(width), phase, name)
        values = defaultdict(list)
        order = {True: [], False: []}
        for r in rounds:
            a, b = (r, width, "control"), (r, width, name)
            first_control = positions[a] < positions[b]
            ref, trial = times[a][case, phase], times[b][case, phase]
            ratio = trial[0] / ref[0]
            order[first_control].append(ratio)
            metrics = {}
            for label, costs in (("control", ref), ("trial", trial)):
                for metric, value in zip(("us", "cpu", "gc"), costs, strict=True):
                    metrics[label + "_" + metric] = value
            for metric, value in metrics.items():
                values[metric].append(value)
            pair = (*key, str(r))
            compare(pairs.pop(pair), dict(metrics, control_first=int(first_control), ratio=ratio), pair)
        ratios = order[True] + order[False]
        assert len(order[True]) == len(order[False]) == count // 2
        center = median(ratios)
        summary = {k: median(v) for k, v in values.items()}
        summary.update(rounds=count, wins=sum(v < 1 for v in ratios), ratio=center,
                       mad=median(abs(v - center) for v in ratios),
                       control_first=median(order[True]), trial_first=median(order[False]))
        compare(totals.pop(key), summary, key)
    assert not pairs and not totals
    print(root.name, len(processes), "processes,", len(plan) * len(processes),
          "measurements,", n_pairs, "pairs and", n_totals, "summaries verified")


if __name__ == "__main__":
    folder, = sys.argv[1:]
    verify(Path(folder))
