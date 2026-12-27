"""Check paired public calls and the compact writer trace with Python 3.10+."""
import csv
from collections import defaultdict
from itertools import product
from math import isfinite
from pathlib import Path
from statistics import median

ROOT = Path(__file__).resolve().parent
SERIES = {
    "base": (4, ("stock", 0), ("control", 0)),
    "active": (4, ("quiet", 0), ("readers", 2)),
    "quiet-trial": (8, ("control", 0), ("finish", 0)),
    "active-trial": (8, ("control", 2), ("finish", 2)),
}
CASES = ["interpreted_forced", "interpreted_ignored", "compiled_forced",
         "compiled_ignored", "tiny"]


def read(path: Path) -> list[dict[str, str]]:
    with path.open() as stream:
        return list(csv.DictReader(stream))


def timing(root: Path) -> list[dict]:
    results = []
    for series, (rounds, reference, comparison) in SERIES.items():
        rows = read(root / series / "pairs.csv")
        assert len(rows) == rounds * 2 * len(CASES), series
        sample = iter(rows)
        times = {}
        for r in range(1, rounds + 1):
            stages = [reference, comparison]
            if r % 2 == 0:
                stages.reverse()
            for order, (stage, width) in enumerate(stages, 1):
                label = "control" if series == "active" else stage
                load = set()
                for case in CASES[::-1] if r % 4 in (2, 3) else CASES:
                    row = next(sample)
                    assert (int(row["round"]), int(row["order"]), row["stage"],
                            int(row["width"]), row["name"]) == (r, order, stage, width, case), row
                    assert row["dll"] == label + "/libR.so", row
                    assert int(row["n"]) == (20000 if case == "tiny" else 200000), row
                    assert float(row["gc_ms"]) >= 0 and isfinite(float(row["gc_ms"])), row
                    hits = int(row["lookups"])
                    assert hits >= 0 and (hits > 0) == (width > 0), row
                    load.add(float(row["external_pinned_cpus"]))
                    for metric in ("elapsed_ns", "cpu_ns"):
                        value = float(row[metric])
                        assert 0 < value and isfinite(value), row
                        times[r, stage, case, metric] = value
                assert len(load) == 1 and isfinite(load.pop())
        for case, metric in product(CASES, ("elapsed_ns", "cpu_ns")):
            a, b = reference[0], comparison[0]
            pairs = [(times[r, a, case, metric], times[r, b, case, metric])
                     for r in range(1, rounds + 1)]
            ratios = [right / left for left, right in pairs]
            center = median(ratios)
            left, right = zip(*pairs)
            results.append(dict(series=series, case=case, metric=metric,
                                reference=a, comparison=b, rounds=rounds,
                                reference_ns=median(left), comparison_ns=median(right),
                                ratio=center, mad=median(abs(x - center) for x in ratios),
                                wins=sum(x < 1 for x in ratios),
                                reference_first=median(ratios[::2]),
                                comparison_first=median(ratios[1::2])))
    return results


def check_windows() -> None:
    rows = read(ROOT / "windows.csv")
    events = read(ROOT / "announcements.csv")
    assert len(rows) == 12
    groups = defaultdict(list)
    for event in events:
        group = groups[event["stage"], int(event["region"])]
        assert int(event["index"]) == len(group) + 1
        group.append(event)
    cleanup = [("SET_PRVALUE", "clearPromise"), ("SET_PRENV", "clearPromise")]
    for row, (stage, region) in zip(rows, product(("control", "finish"), range(1, 7)), strict=True):
        case = ("interpreted", "compiled", "tiny")[(region - 1) % 3]
        assert (row["stage"], int(row["region"]), row["case"],
                int(row["readers"])) == (stage, region, case, int(region > 3))
        group = groups.pop((stage, region), [])
        assert len(group) == int(row["opens"]) == int(row["closes"])
        if region <= 3:
            assert not group
            continue
        plain = [("forcePromise", "forcePromise")]
        compiled = [("setup_bcframe_prom", "bcEval_loop")]
        if stage == "control":
            plain.extend([("SET_PRVALUE", "forcePromise"), ("forcePromise", "forcePromise"),
                          ("SET_PRENV", "forcePromise")])
            compiled.extend([("SET_PRVALUE", "set_promise_value_from_stack"),
                             ("finish_force_promise", "bcEval_loop"),
                             ("SET_PRENV", "finish_force_promise")])
        else:
            plain.append(("R_finish_promise", "forcePromise"))
            compiled.append(("R_finish_promise", "finish_promise_from_stack"))
        patterns = {"interpreted": [plain], "compiled": [compiled],
                    "tiny": [compiled, compiled, [], compiled, plain, plain]}
        calls = defaultdict(list)
        for event in group:
            calls[int(event["promise"])].append((event["caller"].split()[0], event["parent"].split()[0]))
        assert list(calls) == list(range(1, len(patterns[case]) + 1))
        assert list(calls.values()) == [path + cleanup for path in patterns[case]], row
    assert not groups
    print(f"Verified {len(rows)} regions and {len(events)} announcements.")


def verify() -> None:
    identities = read(ROOT / "identity.csv")
    assert [row["name"] for row in identities] == ["stock", "control", "finish"]
    assert len({row["text_sha256"] for row in identities}) == 3
    for row in identities:
        assert row["revision"].startswith("e85781e32c" if row["name"] == "stock" else "068785bb5a")
        assert row["patch"] == ("finish.patch" if row["name"] == "finish" else "")
        for field in ("text_sha256", "src/main/eval.c", "src/main/envir.c",
                      "src/main/memory.c", "src/include/Defn.h"):
            assert len(bytes.fromhex(row[field])) == 32
    check_windows()
    expected = timing(ROOT)
    for saved, result in zip(read(ROOT / "summary.csv"), expected, strict=True):
        assert saved == {key: str(value) for key, value in result.items()}, saved
    print(f"Verified 48 processes, 240 measurements and {len(expected)} summaries.")


if __name__ == "__main__":
    verify()
