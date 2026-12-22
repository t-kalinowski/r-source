"""Run isolated sessions inside the Ubuntu test image and compare serialized values."""

import csv
import os
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from subprocess import STDOUT, TimeoutExpired, run

CALLER = ("stock", "serial", "preload", "active", "postjoin")
MODES = (*CALLER, "worker")
WIDTHS = {"worker": 1, "workers2": 2, "workers5": 5}
LOGS = Path("/work/logs")
with Path("/study/repeat-exclusions.csv").open() as stream:
    EXCLUDED = {r["package"]: r["reason"] for r in csv.DictReader(stream)}


def exercise(package: str, mode: str) -> str:
    prefix = LOGS / f"{package}.{mode}"
    log = Path(f"{prefix}.log")
    bindir = "/opt/R/4.6.2/bin" if mode == "stock" else "/opt/R/4.6.2-threads/bin"
    env = dict(
        os.environ, PATH=f"{bindir}:/usr/local/bin:/usr/bin:/bin", LD_BIND_NOW="1"
    )
    cmd = [f"{bindir}/Rscript", "--vanilla", "/study/session.R", package, mode, prefix]
    with log.open("wb") as file:
        try:
            status = run(
                cmd, env=env, stdout=file, stderr=STDOUT, timeout=120, check=False
            ).returncode
        except TimeoutExpired:
            return "timeout"
    if status < 0:
        return f"signal {-status}"
    if status:
        return f"exit {status}"
    if mode == "stock":
        return "ok"
    if (
        Path(f"{prefix}.dll").read_bytes()
        != (LOGS / f"{package}.stock.dll").read_bytes()
    ):
        return "dll_mismatch"
    if mode in WIDTHS:
        return "ok"
    if (
        Path(f"{prefix}.rds").read_bytes()
        == (LOGS / f"{package}.stock.rds").read_bytes()
    ):
        return "match"
    return "different"


def workers(package: str, mode: str) -> dict[str, str]:
    width = WIDTHS[mode]
    row = {"package": package, "width": str(width)}
    if width > 1 and package in EXCLUDED:
        return dict(row, status="excluded", reason=EXCLUDED[package])
    status = exercise(package, mode)
    if status != "ok":
        return dict(row, status=status)

    prefix = LOGS / f"{package}.{mode}"
    with Path(f"{prefix}.jobs").open() as stream:
        jobs = list(csv.DictReader(stream))
    assert len(jobs) == width
    reference = (LOGS / f"{package}.stock.rds").read_bytes()
    matches = 0
    errors = []
    for i, job in enumerate(jobs, 1):
        if job["error"]:
            errors.append(job["error"])
        else:
            suffix = "" if width == 1 else f".{i}"
            matches += Path(f"{prefix}{suffix}.rds").read_bytes() == reference
    status = "match" if matches == width else "different"
    if errors:
        status = "thread_error"
        row["reason"] = errors[0].removeprefix("background evaluation failed: ")
    return dict(
        row,
        status=status,
        matches=str(matches),
        exclusive=str(sum(int(job["exclusive"]) for job in jobs)),
        native_calls=str(sum(int(float(job["native_calls"])) for job in jobs)),
        promoted=str(sum(int(job["promoted"]) for job in jobs)),
        host_calls=str(sum(int(float(job["host_calls"])) for job in jobs)),
    )


def compare(row: dict[str, str]) -> tuple[dict[str, str], list[dict[str, str]]]:
    package = row["package"]
    del row["sha256"]
    for mode in CALLER:
        row[mode] = exercise(package, mode)
        if mode == "stock" and row[mode] != "ok":
            raise RuntimeError(f"Stock baseline failed. See {package}.stock.log")
    row["dll"] = (LOGS / f"{package}.stock.dll").read_text().strip()
    batches = [workers(package, mode) for mode in WIDTHS]
    row["worker"] = batches[0]["status"]
    row["worker_message"] = batches[0].get("reason", "")
    return row, batches


def main() -> None:
    LOGS.mkdir()
    with Path("/study/packages.csv").open() as manifest:
        ranked = [row for row in csv.DictReader(manifest) if row["rank"]]
    assert len(ranked) == len({row["package"] for row in ranked}) == 200
    assert EXCLUDED.keys() <= {row["package"] for row in ranked}
    columns = [
        "rank",
        "package",
        "downloads",
        "version",
        "dll",
        *MODES,
        "worker_message",
    ]
    totals = {mode: Counter() for mode in (*CALLER, *WIDTHS)}
    batch_columns = [
        "package",
        "width",
        "status",
        "matches",
        "exclusive",
        "native_calls",
        "promoted",
        "host_calls",
        "reason",
    ]
    with (
        Path("results.csv").open("w") as csvfile,
        Path("workers.csv").open("w") as jobs,
        ThreadPoolExecutor(4) as pool,
    ):
        writer = csv.DictWriter(csvfile, fieldnames=columns, lineterminator="\n")
        writer.writeheader()
        batches = csv.DictWriter(jobs, fieldnames=batch_columns, lineterminator="\n")
        batches.writeheader()
        for row, widths in pool.map(compare, ranked):
            writer.writerow(row)
            csvfile.flush()
            batches.writerows(widths)
            jobs.flush()
            for mode in CALLER:
                totals[mode][row[mode]] += 1
            for mode, batch in zip(WIDTHS, widths, strict=True):
                totals[mode][batch["status"]] += 1
            print(
                row["package"],
                *(row[mode] for mode in CALLER),
                *(batch["status"] for batch in widths),
                flush=True,
            )
    for mode, counts in totals.items():
        print(mode, dict(counts))
    failed = []
    for mode, counts in totals.items():
        expected = Counter(match=200)
        if mode == "stock":
            expected = Counter(ok=200)
        elif WIDTHS.get(mode, 1) > 1:
            expected = Counter(match=200 - len(EXCLUDED), excluded=len(EXCLUDED))
        if counts != expected:
            failed.append(mode)
    if failed:
        raise SystemExit(
            f"Default scenarios did not match stock R: {', '.join(failed)}. "
            "See run.log and logs/."
        )


if __name__ == "__main__":
    main()
