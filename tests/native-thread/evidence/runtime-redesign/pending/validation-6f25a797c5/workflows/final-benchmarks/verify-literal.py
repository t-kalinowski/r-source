"""Recompute the complete literal-call summary from its emitted raw CSV."""
import csv
from collections import defaultdict
from math import isclose
from pathlib import Path
from statistics import median
import sys

root = Path(sys.argv[1])
with (root / "raw.csv").open() as stream:
    raw = list(csv.DictReader(stream))
with (root / "summary.csv").open() as stream:
    summary = list(csv.DictReader(stream))

labels = ("stock", "baseline", "previous", "candidate")
schedule = [(build, width) for width in (0, 1, 2, 5) for build in labels
            if build != "stock" or width == 0]
sizes = dict(clock=101, first=1, idle=5, warm=21, burst=7, drop=1, keep=1)
expected = [(r, build, width, phase, i)
            for r in range(1, 7)
            for build, width in (schedule if r % 2 else schedule[::-1])
            for phase, count in sizes.items() for i in range(1, count + 1)]
assert len(raw) == len(expected) == 10686
groups = defaultdict(list)
for row, key in zip(raw, expected, strict=True):
    observed = (int(row["round"]), row["build"], int(row["width"]), row["phase"], int(row["sample"]))
    assert observed == key, (observed, key)
    phase = row["phase"]
    calls = {"drop": 50000, "keep": 50000, "burst": 40}.get(phase, 1)
    elapsed = int(row["elapsed_ns"])
    us = elapsed / 1000 / calls
    assert int(row["calls"]) == calls and elapsed > 0
    assert isclose(float(row["us_per_call"]), us, rel_tol=1e-12)
    groups[row["build"], row["width"], phase].append(us)
assert len(summary) == len(groups) == 91
for row in summary:
    values = groups.pop((row["build"], row["width"], row["phase"]))
    center = median(values)
    assert int(row["samples"]) == len(values)
    assert float(row["median_us"]) == round(center, 6)
    assert float(row["mad_us"]) == round(median(abs(x - center) for x in values), 6)
assert not groups
print("Verified 78 fresh processes, 10,686 observations and 91 literal summaries")
