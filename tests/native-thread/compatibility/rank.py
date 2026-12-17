"""Rank distinct names in a fixed CRAN snapshot by Posit mirror downloads."""

import csv
import gzip
import json
import sys
from subprocess import check_output

START = "2026-11-17"
END = "2026-12-16"
INDEX = f"https://packagemanager.posit.co/cran/{END}/src/contrib/PACKAGES.gz"
COUNTS = f"https://cranlogs.r-pkg.org/downloads/total/{START}:{END}/"


def main() -> None:
    packages = (
        gzip.decompress(check_output(["curl", "-fsSL", INDEX])).decode().splitlines()
    )
    names = sorted({row[9:] for row in packages if row.startswith("Package: ")})
    downloads: dict[str, int] = {}
    for offset in range(0, len(names), 200):
        batch = names[offset : offset + 200]
        rows = json.loads(check_output(["curl", "-fsSL", COUNTS + ",".join(batch)]))
        assert {r["package"] for r in rows} == set(batch)
        assert all((r["start"], r["end"]) == (START, END) for r in rows)
        downloads.update({r["package"]: r["downloads"] for r in rows})
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["rank", "package", "downloads"])
    for i, name in enumerate(sorted(names, key=lambda name: -downloads[name]), start=1):
        writer.writerow([i, name, downloads[name]])


if __name__ == "__main__":
    main()
