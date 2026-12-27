"""Verify the archived instruction counts, paired baseline and correctness records."""
from collections import Counter, defaultdict
import csv
from itertools import product
from math import isclose
from pathlib import Path
import re
from statistics import median

root = Path(__file__).resolve().parent
series = ["control", "fast"]


def read(file: str) -> list[dict[str, str]]:
    with (root / file).open() as src:
        return list(csv.DictReader(src))


def check_builds() -> None:
    results = read("checks/results.csv")
    stock, = read("checks/stock.csv")
    tests = [line.split() for line in (root / "checks/passes.txt").read_text().splitlines()]
    runs = list(product(["selected", "asan", "tsan"], series))
    assert len(tests) == len({tuple(t) for t in tests}) == 162
    assert len({t[3] for t in tests}) == 27
    assert Counter((mode, name) for state, mode, name, _ in tests if state == "PASS") == {
        run: 27 for run in runs}
    for row, key in zip(results, runs, strict=True):
        assert (row["mode"], row["name"]) == key
        assert row["rds_sha256"] == stock["sha256"] and row["bytes"] == stock["bytes"]
    assert len({r["text_sha256"] for r in results}) == 6
    assert len({r["subset_sha256"] for r in results}) == 2
    libs = read("profiles/libraries.csv")
    for info in libs:
        if info["name"] == "candidate":
            expected, = (r for r in results if r["mode"] == "selected" and r["name"] == info["series"])
            assert info["text_sha256"] == expected["text_sha256"]
    assert {r["sha256"] for r in libs if r["series"] == "control"} == {
        r["sha256"] for r in read("baseline/libraries.csv")}
    assert len({r["sha256"] for r in libs if r["name"] == "stock"}) == 1
    positions = {(r["name"], r["symbol"]): (r["position"], r["bytes"]) for r in read("symbols.csv")}
    for symbol in ("bcEval_loop", "Rf_eval", "R_forceAndCall", "Rf_evalListKeepMissing",
                   "do_lapply", "CONS_NR"):
        assert positions["control", symbol] == positions["fast", symbol]
    print("Verified six builds, 162 check records and the stock RDS digest")


def check_profiles() -> None:
    groups = defaultdict(Counter)
    jobs = [("stock", 0, 1), ("candidate", 0, 1), *(("candidate", 2, i) for i in (1, 2, 3))]
    expected = list(product(series, jobs))
    for row, (trial, (name, width, thread)) in zip(read("profiles/threads.csv"), expected, strict=True):
        assert (row["series"], row["name"], int(row["width"]), int(row["thread"])) == (
            trial, name, width, thread)
        path = root / "profiles" / f"{trial}-{name}{width}.cg-{thread:02}.txt"
        raw, annotated = path.read_text().split("Annotated\n")
        assert f"thread: {thread}\nevents: Ir\n" in raw
        total, = re.findall(r"^totals: (\d+)$", raw, re.MULTILINE)
        displayed, = re.findall(r"^ *([\d,]+)  PROGRAM TOTALS$", annotated, re.MULTILINE)
        assert row["total"] == total == displayed.replace(",", "")
        for key in list(row)[5:]:
            pattern = rf"^([\d,]+)  src/main/\w+\.c:{key} \[libR\.so\]$"
            hits = re.findall(pattern, annotated, re.MULTILINE)
            assert len(hits) <= 1 and int(row[key]) <= int(total)
            assert sum(int(x.replace(",", "")) for x in hits) == int(row[key]), (path, key)
        if width and thread == 1:
            assert "calls=" not in raw and int(row["do_subset2"]) == 0
            continue
        # The incoming call includes instructions assigned to an inline header.
        ident, = re.findall(r"^fn=\((\d+)\) do_subset2$", raw, re.MULTILINE)
        (calls, cost), = re.findall(
            rf"^cfn=\({ident}\)(?: do_subset2)?\ncalls=(\d+) \d+\n\* (\d+)$",
            raw, re.MULTILINE)
        headers = re.findall(r"^([\d,]+)  src/include/\w+\.h:do_subset2$", annotated, re.MULTILINE)
        inline = sum(int(x.replace(",", "")) for x in headers)
        loaded = int(row["do_subset2"])
        assert 0 < int(cost) == loaded + inline <= int(total)
        group = groups[trial, name, width]
        group.update(calls=int(calls), total=int(total), do_subset2=loaded, inline=inline,
                     inclusive=int(cost))
    summary = read("profiles/summary.csv")
    assert len(summary) == len(groups) == 6
    for row in summary:
        trial, scope, width = row["series"], row["scope"], int(row["width"])
        name = "stock" if scope == "stock" else "candidate"
        group = groups.pop((trial, name, width))
        assert row["expression"] == ("mtlapply" if width else "lapply")
        assert group == {k: int(row[k]) for k in group} and group["calls"] == 4000
        print(trial, scope, group["inclusive"], "of", group["total"], "instructions in [[")
    assert not groups


def check_baseline() -> None:
    jobs = [("stock", 0), ("candidate", 0), ("candidate", 2), ("candidate", 5)]
    times = {}
    log = iter(read("baseline/processes.csv"))
    for r in range(1, 5):
        for order, (name, width) in enumerate(jobs if r % 2 else reversed(jobs), 1):
            proc = next(log)
            raw = f"{r}-{order}-w{width}-{name}.csv"
            assert (proc["raw"], proc["lib"]) == (raw, name + "/libR.so")
            assert (int(proc["round"]), int(proc["order"]), proc["build"],
                    int(proc["width"])) == (r, order, name, width)
            samples = defaultdict(list)
            rows = read("baseline/" + raw)
            assert len(rows) == 98
            for row in rows:
                assert int(row["width"]) == width
                us = float(row["us_per_call"])
                assert isclose(us * int(row["calls"]), 1000 * float(row["elapsed_ms"]), rel_tol=1e-12)
                samples[row["workload"], row["phase"]].append(us)
            for (case, phase), values in samples.items():
                times[r, name, width, case, phase] = median(values)
    assert next(log, None) is None
    plan = product(("identity", "increment", "distinct", "named", "balanced"),
                   ("warm", "drop", "keep"), (2, 5))
    for row, (case, phase, width) in zip(read("baseline/summary.csv"), plan, strict=True):
        assert (row["case"], row["phase"], int(row["width"])) == (case, phase, width)
        stock, serial, test = [[times[r, name, w, case, phase] for r in range(1, 5)]
                               for name, w in [jobs[0], jobs[1], ("candidate", width)]]
        ratio = [x / y for x, y in zip(test, serial)]
        assert [float(x) for x in list(row.values())[3:]] == [
            median(stock), median(serial), median(test),
            median(x / y for x, y in zip(test, stock)), median(ratio),
            median(abs(x - median(ratio)) for x in ratio)]
    print("Verified 16 baseline processes and 30 paired comparisons")


if __name__ == "__main__":
    check_builds()
    check_profiles()
    check_baseline()
