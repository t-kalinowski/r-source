"""Independently cross-check the released build, logs, and selected test sets."""
import hashlib
import csv
import json
import os
import subprocess
import sys
from itertools import product
from pathlib import Path

root = Path(os.environ["W"])
src = Path(os.environ["SRC"])
logs = root / "logs"
tag, = sys.argv[1:]
revision = (root / "final-rev").read_text().strip()
rev = revision[:10]
release = root / f"release-{rev}"
check = root / "check-all" / rev
regular = root / "out" / tag
ubsan = root / "debug" / f"ubsan-{rev}"
barrier = root / "debug" / f"barrier-{rev}"
gcc14 = root / "debug" / f"gcc14-{rev}"

def passes(path: Path) -> list[str]:
    return [s.removeprefix("PASS ") for s in path.read_text().splitlines() if s.startswith("PASS ")]

def matching(suite: Path, results: Path) -> None:
    assert passes(suite) == checks, suite
    assert passes(results / "lifecycle.log") == scenarios, results
    diagnostics = ["ERROR: AddressSanitizer", "AddressSanitizer:DEADLYSIGNAL", "WARNING: ThreadSanitizer",
                   "FATAL: ThreadSanitizer", "SUMMARY: ThreadSanitizer", "SUMMARY: UndefinedBehaviorSanitizer",
                   "runtime error:"]
    for log in results.rglob("*.log"):
        data = log.read_bytes()
        for needle in diagnostics:
            assert needle.encode() not in data, (needle, log)
    print(suite, len(checks), len(scenarios))

def logtext(name: str) -> str:
    return (logs / f"{tag}-{name}").read_text()

def digest(file: Path) -> str:
    return hashlib.sha256(file.read_bytes()).hexdigest()

subprocess.run(["git", "diff", "--quiet", revision, "--", "src", "configure",
                "tests/Makefile.common", "tests/native-thread/run.sh",
                "tests/native-thread/lifecycle.py", ":(glob)tests/native-thread/*.R",
                "tests/native-thread/fixtures"], cwd=src, check=True)
checks = passes(logs / f"{tag}-suite")
scenarios = passes(regular / "lifecycle.log")
assert len(checks) == 137 and "lifecycle" in checks
assert len(scenarios) == len(set(scenarios)) == 20 and "quit_cancel" in scenarios
for kind in ("", "-asan", "-tsan"):
    matching(logs / f"{tag}{kind}-suite", root / "out" / (tag + kind))
matching(ubsan / "suite.log", ubsan / "out")
matching(gcc14 / "suite.log", gcc14 / "out")
assert not (gcc14 / "header-diff.log").read_bytes()
assert json.loads((gcc14 / "symbols.json").read_text()) == json.loads(logtext("symbols"))
assert (gcc14 / "upstream.log").read_text().count("OK\n") == 71
flags = (gcc14 / "Makeconf").read_text().splitlines()
assert any(s.startswith("CC = gcc-14 ") for s in flags)
assert "CFLAGS = -g -O3" in [s.strip() for s in flags]
matching(release / "full-suite/suite.log", release / "full-suite")
strict = passes(barrier / "cases.log")
assert len(strict) == len(set(strict)) == 24 and "live-options" in strict
for case in ("startup", "control", "maps", "parents", "park", "pending"):
    report = (root / "refined-shutdown-memory" / (case + ".log")).read_text()
    assert report.count("Processing thread ") == 1
    assert not any(value in report for value in ("ERROR: ", "SUMMARY: ", "DEADLYSIGNAL", "LeakSanitizer:"))
    assert ("makecontext/swapcontext" in report) == (case not in ("startup", "control"))
assert logtext("headers") == ""
assert json.loads(logtext("symbols")) == dict(upstream_count=1256, candidate_count=1256, removed=[], type_changed={}, added=[])
assert logtext("upstream").count("OK\n") == 71
assert logtext("gct-all").count(" OK\n") == 9
assert "Serial and unavailable backend checks passed" in logtext("none-smoke")
assert logtext("contention").count("total reads") == 3
assert "Serial results, map results and installed documentation passed" in logtext("serial-probes")
handoffs = logs / f"{tag}-scheduling"
limits = logs / f"{tag}-pressure"
expected = subprocess.check_output([sys.executable, "-B", root / "pressure-checks/run.py", "--list"],
                                   text=True).splitlines()
assert len(expected) == len(set(expected)) == 45
for variant in ("regular", "asan", "tsan", "ubsan", "gcc14"):
    assert passes(limits / f"{variant}.log") == expected, variant
print("Heap limits", len(expected), "cases on five builds")
for variant in ("regular", "asan", "tsan", "ubsan", "gcc14"):
    stress = [f"{width} {changed} {outcome} {compiled} {full} passed"
              for compiled, width in product(("FALSE", "TRUE"), (2, 5))
              for changed, outcome, full in product((1, width, 8),
                    ("none", "promise", "callback"), ("FALSE", "TRUE"))]
    observed = (handoffs / f"{variant}-stress.log").read_text().splitlines()
    assert [line for line in observed if line.endswith(" passed")] == stress
    for case, phrase in (("maskscope", "Temporary native mask survived the wait"),
                         ("fork", "Fork rejection preserved parent jobs, cancellation and events"),
                         ("strings", "Worker strings survived three child collections and parent handoff"),
                         ("serial", "Serial child maps shared lazy arguments until the closures returned"),
                         ("pool-pipe", "Both children released both ends of the parent's notification pipe"),
                         ("single", "Resize, two-way map, nested wait and cancellation passed on one CPU"),
                         ("startup-one", "A serial map registered its arguments before the first worker started"),
                         ("startup-six", "A serial map registered its arguments before the first worker started"),
                         ("descriptors", "Failed pool starts left no pipes and a later submission succeeded"),
                         ("chain", "Fresh calls, parked callbacks and failures survived a gated burst"),
                         ("successor", "A queued future ran after the remaining map inputs")):
        assert phrase in (handoffs / f"{variant}-{case}.log").read_text()
    assert "All R descendants exited" in (handoffs / f"{variant}-fork.log").read_text()
    assert (handoffs / f"{variant}-redispatch.log").read_text().count("PASS parked, same-target requests") == 4
    assert (handoffs / f"{variant}-sibling-wave.log").read_text().count("0 children still queued") == 6
    assert "Only the requested target got the released slot" in (handoffs / f"{variant}-select.log").read_text()
    runs = (handoffs / f"{variant}-resize.log").read_text().splitlines()
    assert len([line for line in runs if "sibling" in line and "child 1 any" in line and "queued" not in line]) == 8
    for case in ("cancel-head", "multi-head"):
        observed = (handoffs / f"{variant}-{case}.log").read_text()
        assert observed.count('"running"') + observed.count('"succeeded"') == 8 and '"queued"' not in observed
for variant in ("build", "asan", "tsan"):
    assert logtext(f"graph-{variant}").count("retained their values and worker numbers") == 2
    assert "108 jobs" in (logs / f"{tag}-{variant}-extra/fan-in" if variant != "build"
                          else logs / f"{tag}-extra/fan-in").read_text()
assert "PASS RStudio session" in logtext("embed") and "PASS Positron Ark kernel" in logtext("embed")
assert "PASS 32 single and 384 chained HTTP jobs" in logtext("loopback")
assert "No script errors or network requests" in logtext("browser")
assert (release / "revision").read_text().strip() == revision
assert (check / "status.tsv").read_text().count("Status: OK") == 29
assert len((check / "sources.log").read_text().splitlines()) == 4
def menu(path: Path) -> list[str]:
    return [s.split("\t")[0] for s in path.read_text().splitlines() if s and s[0] != "#"]
assert menu(check / "indexes/repositories") == menu(check / "build/etc/repositories")
controls = root / "check-all/edd2341600"
assert "No matching repositories found for R-Forge" in (controls / "shortened-registry/check-all.log").read_text()
assert (controls / "shortened-registry/packages.sha256").read_bytes() == (check / "packages.sha256").read_bytes()
assert "cannot open file '/indexes/CRAN/web/packages/packages.rds'" in (controls / "install-only/check-all.log").read_text()
assert (controls / "install-only/packages.sha256").read_bytes() == (check / "packages.sha256").read_bytes()
for line in (check / "web.sha256").read_text().splitlines():
    sha, rel = line.split()
    assert digest(check / "indexes/CRAN" / rel) == sha
for output in (check / "cran-web-smoke.log", check / "build/tests/CRANtools.Rout"):
    result = output.read_text()
    assert "CRAN__> summarize_CRAN_check_status(" in result and "Time elapsed:" in result
assert 'oldrepos <- setRepositories(name = c("CRAN", "R-Forge"))' in (check / "build/tests/Examples/utils-Ex.Rout").read_text()
assert "unable to access index" not in (check / "check-all.log").read_text()
assert len({digest(check / (n + ".text")) for n in ("installed", "build", "after")}) == 1
print("Installer digest", digest(release / "output/r-threads.deb"))
assert digest(release / "output/r-threads.deb") in (root / "verify.md").read_text()
assert "1548 verified processes 2218 byte matches" in logtext("replay.log")
with (root / "compat/installed.csv").open() as f:
    packages = list(csv.DictReader(f))
assert len(packages) == 240 and {p["Built"].split(";")[0] for p in packages} == {"R 4.6.0"}
with (root / "compat" / ("compare-" + rev) / "workers.csv").open() as f:
    workers = list(csv.DictReader(f))
assert len(workers) == 600
report = (root / "verify.md").read_text()
for width, calls in [(1, 200), (2, 348), (5, 870)]:
    matched = [r for r in workers if int(r["width"]) == width and r["status"] == "match"]
    for row in matched:
        assert 0 <= int(row["promoted"]) <= int(row["exclusive"]) <= int(row["matches"]), row
    total, exclusive, end = [sum(int(r[field]) for r in matched) for field in ("matches", "exclusive", "promoted")]
    assert total == calls
    # First-use shared promises can change which jobs take exclusive
    # access. Check the reported observations against this replay.
    assert f"| {width} | {total} | {total-exclusive} | {exclusive-end} | {end} |" in report
print("Runtime", revision, "validated")
