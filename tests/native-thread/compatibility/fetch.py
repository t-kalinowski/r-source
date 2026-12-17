"""Fetch the pinned Ubuntu 24.04 x86-64 R 4.6 binary archives from Posit."""

import csv
import hashlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from subprocess import run

REPO = "https://packagemanager.posit.co/cran/__linux__/noble/2026-12-16/src/contrib"
AGENT = "R (4.6.2 x86_64-pc-linux-gnu x86_64 linux-gnu)"


def fetch(row: dict[str, str]) -> str:
    name = f"{row['package']}_{row['version']}.tar.gz"
    archive = Path("packages") / name
    run(["curl", "-fsSL", "-A", AGENT, "-o", archive, f"{REPO}/{name}"], check=True)
    with archive.open("rb") as file:
        if hashlib.file_digest(file, "sha256").hexdigest() != row["sha256"]:
            raise ValueError(f"{name} does not match the recorded archive")
    return name


if __name__ == "__main__":
    Path("packages").mkdir()
    with (
        Path(__file__).with_name("packages.csv").open() as lock,
        ThreadPoolExecutor(4) as pool,
    ):
        for package in pool.map(fetch, csv.DictReader(lock)):
            print(package, flush=True)
