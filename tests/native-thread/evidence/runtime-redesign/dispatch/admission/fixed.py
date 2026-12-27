"""Compare three map runner initializers at the same address on Linux x86-64."""
from argparse import ArgumentParser
from collections import defaultdict
import csv
from hashlib import sha256
import os
from pathlib import Path
from statistics import median
import subprocess
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
from trace import calls

NAMES = ("base", "split", "entry")
ORDERS = ("012", "210", "021", "120", "102", "201")


def edit(text: str, old: str, new: str) -> str:
    assert text.count(old) == 1
    return text.replace(old, new)


def prepare(source: Path, out: Path) -> None:
    base = (source / "src/main/threads.c").read_text()
    old = """        *task = (RTTask) { .job = map->entry.job, .map = map, .handle = 1,
                           .event_fd = -1 };
"""
    split = """        *task = (RTTask) { .map = map, .handle = 1, .event_fd = -1 };
        task->job = map->entry.job;
"""
    entry = """        *task = map->entry;
        /* The entry can still link the map to other ready jobs. */
        task->queue_next = task->queue_previous = NULL;
"""
    anchor = "    map->entry.map = map;"
    template = edit(base, anchor, anchor + """
    map->entry.handle = 1;
    map->entry.event_fd = -1;""")
    with (HERE / "sources.csv").open() as f:
        digests = {row["build"]: row["threads_sha256"] for row in csv.DictReader(f)}
    definitions = []
    for name, body in zip(NAMES, (old, split, entry), strict=True):
        original = edit(template if name == "entry" else base, old, body)
        assert sha256(original.encode()).hexdigest() == digests[name]
        folder = out / name
        folder.mkdir()
        (folder / "threads.c").write_text(original)
        definitions.append("INITIALIZER(" + name + ")\n{\n" + body + "}\n")
        # Only the active function has a fixed address. Its two peers are never called.
        order = [name] + [n for n in NAMES if n != name]
        body = "\n".join(f"    KEEP(*(.trial_{n}))\n    . = ALIGN(64);" for n in order)
        (folder / "order.ld").write_text("""SECTIONS {
  .admission ALIGN(CONSTANT(MAXPAGESIZE)) : {
    HIDDEN(trial_initialize = .);
""" + body + """
  }
}
INSERT AFTER .bss;
""")

    code = edit(template, old, """        double begin = R_live_time();
        trial_initialize(task, map);
        double end = R_live_time();
""")
    anchor = "        if (at >= map->length) continue;"
    code = edit(code, anchor, anchor + "\n        double claimed = R_live_time();")
    code = edit(code, "        register_task_locked(task);\n        return task;",
                """        register_task_locked(task);
        double registered = R_live_time();
        if (total_admissions >= 16384) abort();
        observations[total_admissions++] = (Admission) {
            map->length, at, worker->index, task == &worker->runner,
            claimed, begin, end, registered
        };
        return task;""")
    anchor = "    RTWorker *worker = data;"
    code = edit(code, anchor, anchor + "\n    pin_trial(worker->index + 1);")
    anchor = "        R_thread_prepare_exit = shutdown_pool;"
    code = edit(code, anchor, anchor + "\n        pin_trial(0);\n        if (atexit(report_admissions)) abort();")
    header = edit((HERE / "admission.h.in").read_text(), "@INITIALIZERS@", "\n".join(definitions))
    anchor = "static RTTask *next_for_worker(RTWorker *worker)"
    (out / "threads.c").write_text(edit(code, anchor, header + "\n" + anchor))


def layout(lib: Path, name: str) -> tuple[int, bytes, list[str]]:
    symbols = subprocess.check_output(["nm", "-n", lib], text=True).splitlines()
    addresses = {r.split()[2]: int(r.split()[0], 16) for r in symbols if len(r.split()) == 3}
    start = addresses["trial_initialize"]
    assert start % 4096 == 0 and addresses["trial_" + name] == start
    data = [r for r in symbols if len(r.split()) == 3 and r.split()[1] in ("b", "B", "d", "D")]
    sections = subprocess.check_output(["objdump", "-h", lib], text=True).splitlines()
    text, = [r.split() for r in sections if " .text " in r]
    with lib.open("rb") as f:
        f.seek(int(text[5], 16))
        body = f.read(int(text[2], 16))
    assert len(body) == int(text[2], 16) > 0
    return start, body, data


def medians(report: Path, events: Path) -> list[dict]:
    labels = list(calls(report.read_text()))
    groups = defaultdict(list)
    index = -1
    with events.open() as f:
        for event in csv.DictReader(f):
            first = int(event["at"]) == 0
            if first:
                index += 1
            case, phase, inputs = labels[index]
            assert index >= 0 and event["inputs"] == inputs
            if phase in ("drop", "keep"):
                groups[case, phase, "first" if first else "later"].append(event)
    assert index + 1 == len(labels)
    rows = []
    for (case, phase, claim), records in groups.items():
        times = {k: median(int(r[k]) for r in records)
                 for k in ("prepare_ns", "copy_ns", "register_ns", "total_ns")}
        local = sum(int(r["local"]) for r in records)
        rows.append(dict(workload=case, phase=phase, claim=claim,
                         admissions=len(records), local=local, **times))
    return rows


def run(source: Path, build: Path, out: Path) -> None:
    assert os.sched_getaffinity(0) == set(range(6))
    out.mkdir()
    prepare(source, out)
    subprocess.run(["make", "-C", build / "src/main", "-f", HERE / "fixed.mk",
                    f"source={(source / 'src/main').resolve()}", f"scratch={out}", "fixed"], check=True)
    libs = [out / name / "libR.so" for name in NAMES]
    checks = [layout(lib, name) for lib, name in zip(libs, NAMES, strict=True)]
    assert checks[0] == checks[1] == checks[2]
    for name in NAMES:
        assembly = subprocess.check_output(["objdump", "-d", "-j", ".trial_" + name,
                                            out / "threads.o"], text=True)
        print(name, "repeated instructions", [line for line in assembly.splitlines() if "rep " in line])
    harness = out / "map-benchmark.R"
    harness.write_bytes((source / "tests/native-thread/map-benchmark.R").read_bytes() + b"""
stopifnot(any(endsWith(readLines("/proc/self/maps"),
                       normalizePath(Sys.getenv("EXPECTED_LIBR"), mustWork = TRUE))))
""")
    env = dict(os.environ, OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1", TMPDIR=str(out),
               R_PROFILE_USER="/dev/null", R_ENVIRON_USER="/dev/null")
    results = []
    for i, order in enumerate(ORDERS, 1):
        widths = (2, 5) if i % 2 else (5, 2)
        for j, (w, k) in enumerate(((w, int(k)) for w in widths for k in order), 1):
            raw = out / f"{i}-{j}-{NAMES[k]}-w{w}.csv"
            events = raw.with_suffix(".events")
            env.update(ENTRY_TRACE=str(events), EXPECTED_LIBR=str(libs[k]),
                       R_LD_LIBRARY_PATH=f"{libs[k].parent}:{build}/lib:/usr/local/lib")
            with raw.open("x") as f:
                subprocess.run([build / "bin/Rscript", "--vanilla", harness, str(w),
                                "quick", "identity", "increment"], env=env, cwd=out, stdout=f, check=True)
            for row in medians(raw, events):
                results.append(dict(round=i, order=j, width=w, build=NAMES[k], **row))
    with (out / "admission.csv").open("x") as f:
        writer = csv.DictWriter(f, list(results[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(results)


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    for argument in ("source", "build", "output"):
        parser.add_argument(argument, type=Path)
    args = parser.parse_args()
    run(args.source.resolve(), args.build.resolve(), args.output.resolve())
