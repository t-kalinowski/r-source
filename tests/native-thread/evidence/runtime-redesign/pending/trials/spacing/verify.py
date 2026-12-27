"""Audit a complete spacing comparison without starting R."""
from argparse import ArgumentParser
from collections import defaultdict
import csv
from hashlib import sha256
from math import isfinite
from pathlib import Path
from statistics import median
import subprocess

ROLES = ("control", "trial")
GAPS = ("direct", "timers", "benchmark", "sum1", "sum2", "sum3", "sum4")
METRICS = ("gap_us", "map_us", "quiet_cpu_us", "idle_cpu_us", "quiet_session_us",
           "idle_session_us", "quiet_wall_us", "idle_wall_us", "total_cpu_us")


def read(path: Path) -> list[dict]:
    with path.open() as f:
        return list(csv.DictReader(f))


def identify(role: str, lib: Path) -> dict:
    """Check the overlay's build record and hash the entire library separately."""
    name = lib.parent.name
    row, = [r for r in read(lib.parent.parent / "identity.csv") if r["name"] == name]
    table = subprocess.check_output(["objdump", "-h", lib], text=True)
    text, = [s.split() for s in table.splitlines() if " .text " in s]
    size, offset = int(text[2], 16), int(text[5], 16)
    body = lib.read_bytes()
    assert sha256(body[offset:offset + size]).hexdigest() == row["text_sha256"], lib
    source = lib.parent / "src/main/threads.c"
    assert sha256(source.read_bytes()).hexdigest() == row["threads"], source
    return dict(build=role, name=name, lib_sha256=sha256(body).hexdigest(),
                text_sha256=row["text_sha256"], threads=row["threads"])


def verify(out: Path, smoke: bool, names: list[str], libraries: Path | None) -> None:
    identities = read(out / "identity.csv")
    paths = {}
    for role, name, row in zip(ROLES, names, identities, strict=True):
        assert (row["build"], row["name"]) == (role, name)
        paths[role] = f"{name}/libR.so"
        if libraries is not None:
            assert row == identify(role, libraries / paths[role]), name
    for field in ("lib_sha256", "text_sha256", "threads"):
        hashes = {bytes.fromhex(row[field]) for row in identities}
        assert len(hashes) == 2 and all(len(h) == 32 for h in hashes), field

    rounds, reps = (1, 1) if smoke else (6, 21)
    rows = iter(read(out / "raw.csv"))
    data = defaultdict(lambda: defaultdict(list))
    launches = [(2, "control"), (2, "trial"), (5, "control"), (5, "trial")]
    for i in range(1, rounds + 1):
        for width, role in (launches if i % 2 else reversed(launches)):
            for work in ("identity", "increment"):
                for j in range(reps):
                    k = j % len(GAPS)
                    for gap in GAPS[k:] + GAPS[:k]:
                        row = next(rows)
                        expected = (str(i), str(width), role, paths[role], work, gap, str(j + 1))
                        fields = ("round", "width", "build", "lib", "work", "gap", "sample")
                        assert tuple(row.pop(f) for f in fields) == expected, (expected, row)
                        assert tuple(row) == METRICS
                        dt = {f: float(v) for f, v in row.items()}
                        assert all(isfinite(x) and x >= 0 for x in dt.values()), expected
                        dt["extra_cpu_us"] = dt["quiet_cpu_us"] - dt["idle_cpu_us"]
                        for metric, value in dt.items():
                            data[str(width), work, gap, metric][role, i].append(value)
    assert next(rows, None) is None

    for row in read(out / "summary.csv"):
        key = tuple(row.pop(f) for f in ("width", "work", "gap", "metric"))
        groups = data.pop(key)
        pairs = [(median(groups["control", i]), median(groups["trial", i]))
                 for i in range(1, rounds + 1)]
        ratio = median(b / a for a, b in pairs) if all(a > 0 for a, b in pairs) else None
        expected = dict(control_us=median(a for a, b in pairs), trial_us=median(b for a, b in pairs),
                        paired_delta_us=median(b - a for a, b in pairs), paired_ratio=ratio,
                        trial_lower=sum(b < a for a, b in pairs), pairs=rounds)
        assert {k: float(v) if v else None for k, v in row.items()} == expected, key
    assert not data, list(data)


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("out", type=Path)
    parser.add_argument("--smoke", action="store_true")
    parser.add_argument("--libraries", type=Path)
    parser.add_argument("--names", nargs=2, default=["control", "selector"])
    args = parser.parse_args()
    verify(args.out, args.smoke, args.names, args.libraries)
