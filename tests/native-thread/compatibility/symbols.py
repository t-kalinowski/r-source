"""Check the libR exports and direct imports of the ranked package libraries."""

import csv
from collections import defaultdict
from collections.abc import Iterator
from pathlib import Path
from subprocess import check_output


def symbols(path: Path) -> Iterator[tuple[str, bool, str, str]]:
    output = check_output(["readelf", "--dyn-syms", "--wide", path], text=True)
    for line in output.splitlines():
        fields = line.split()
        if len(fields) < 8 or not fields[0].endswith(":"):
            continue
        _, _, size, kind, binding, visibility, section, name, *_ = fields
        if binding in ("GLOBAL", "WEAK", "UNIQUE"):
            data_size = size if kind in ("OBJECT", "TLS") else ""
            yield name, section == "UND", f"{kind} {binding} {visibility}", data_size


def exports(runtime: str) -> dict[str, tuple[str, str]]:
    path = Path(f"/opt/R/{runtime}/lib/R/lib/libR.so")
    return {
        name: (kind, size)
        for name, undefined, kind, size in symbols(path)
        if not undefined
    }


def main() -> None:
    stock, fork = exports("4.6.2"), exports("4.6.2-threads")
    with Path("/study/results.csv").open() as manifest:
        libraries = sorted(
            Path("library") / row["package"] / "libs" / dll
            for row in csv.DictReader(manifest)
            for dll in row["dll"].split()
        )
    clients = defaultdict(list)
    for path in libraries:
        for name, undefined, _, _ in symbols(path):
            if undefined and name in stock:
                clients[name].append(str(path))

    assert stock and fork and clients
    with Path("symbols.csv").open("w") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        header = ["stock_type", "stock_data_bytes", "fork_type", "fork_data_bytes"]
        writer.writerow(["symbol", *header, "imported_by"])
        for name in sorted(stock.keys() | fork.keys()):
            before = stock.get(name, ("", ""))
            after = fork.get(name, ("", ""))
            paths = " ".join(clients.get(name, []))
            writer.writerow([name, *before, *after, paths])

    shared = stock.keys() & fork.keys()
    missing = stock.keys() - fork.keys()
    changed = {s for s in shared if stock[s][0] != fork[s][0]}
    resized = {s for s in shared if stock[s][1] != fork[s][1]}
    data = {s for s in stock if stock[s][1]}
    print(f"Stock exports {len(stock)} ({len(data)} data), fork exports {len(fork)}")
    print(
        f"{len(libraries)} libraries import {len(clients)} stock symbols "
        f"({len(data.intersection(clients))} data)"
    )
    print("Added", sorted(fork.keys() - stock.keys()))
    print("Missing", sorted(missing))
    print("Changed type, binding or visibility", sorted(changed))
    for name in sorted(resized):
        print(name, "bytes", stock[name][1], "to", fork[name][1])

    # The fork extends the internal primitive table. Check for direct users.
    if missing or changed or resized - {"R_FunTab"} or resized.intersection(clients):
        raise SystemExit("Incompatible libR exports. See symbols.csv")


if __name__ == "__main__":
    main()
