"""Run isolated sessions inside the Ubuntu test image and compare serialized values."""

import csv
import os
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from subprocess import STDOUT, TimeoutExpired, run

MODES = ("stock", "serial", "preload", "active", "postjoin", "worker")
LOGS = Path("/work/logs")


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
    if status == 1:
        if Path(f"{prefix}.thread-error").exists():
            return "thread_error"
        if "cannot change locale while shared-heap jobs are active" in log.read_text():
            return "locale_call" if Path(f"{prefix}.dll").exists() else "locale_load"
    if status:
        return f"exit {status}"
    result = Path(f"{prefix}.rds").read_bytes()
    if mode == "stock":
        return "ok"
    if result == (LOGS / f"{package}.stock.rds").read_bytes():
        return "match"
    return "different"


def compare(row: dict[str, str]) -> dict[str, str]:
    package = row["package"]
    del row["sha256"]
    for mode in MODES:
        row[mode] = exercise(package, mode)
        if mode == "stock" and row[mode] != "ok":
            raise RuntimeError(f"Stock baseline failed. See {package}.stock.log")
    row["dll"] = (LOGS / f"{package}.stock.dll").read_text().strip()
    if row["worker"] == "thread_error":
        reason = (LOGS / f"{package}.worker.thread-error").read_text().strip()
        row["worker_message"] = reason.removeprefix("background evaluation failed: ")
    return row


def main() -> None:
    LOGS.mkdir()
    with Path("/study/packages.csv").open() as manifest:
        ranked = [row for row in csv.DictReader(manifest) if row["rank"]]
    assert len(ranked) == len({row["package"] for row in ranked}) == 200
    columns = [
        "rank",
        "package",
        "downloads",
        "version",
        "dll",
        *MODES,
        "worker_message",
    ]
    totals = {mode: Counter() for mode in MODES}
    with Path("results.csv").open("w") as csvfile, ThreadPoolExecutor(4) as pool:
        writer = csv.DictWriter(csvfile, fieldnames=columns, lineterminator="\n")
        writer.writeheader()
        for row in pool.map(compare, ranked):
            writer.writerow(row)
            csvfile.flush()
            for mode in MODES:
                totals[mode][row[mode]] += 1
            print(row["package"], *(row[mode] for mode in MODES), flush=True)
    for mode, counts in totals.items():
        print(mode, dict(counts))
    if totals["serial"]["match"] != 200 or totals["postjoin"]["match"] != 200:
        raise SystemExit(
            "A caller result differed from stock R while no job was active"
        )


if __name__ == "__main__":
    main()
