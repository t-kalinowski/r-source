"""Run the supplemental heap-limit checks, one R session per case."""

from __future__ import annotations

import argparse
import subprocess
import sys
from collections.abc import Iterator
from pathlib import Path


def cases() -> Iterator[tuple[str, ...]]:
    for probe in ("future", "map"):
        for kind in ("single", "combined", "spare", "node"):
            yield probe, kind
    for kind in ("alias", "dropped", "single", "pair"):
        yield "batched", kind
    yield ("lazy",)
    for kind in ("condition", "promote", "promoted-value", "write"):
        for mb in ("0", "24"):
            yield "pressure", kind, mb
    for kind in ("node", "old", "pressure", "set", "options", "submit", "then",
                 "promise", "compiled", "cycle", "map", "lazy", "payload"):
        yield "share", kind
    for kind in ("keep", "drop"):
        yield "input", kind
    for kind in ("promise", "seed", "caller"):
        yield "promote", kind
    yield ("nodes",)
    for kind in ("exclusive", "host", "native", "unwind", "seed"):
        yield "access", kind


def check(rscript: str, case: tuple[str, ...]) -> None:
    script = Path(__file__).resolve().with_name(case[0] + ".R")
    result = subprocess.run(
        [rscript, "--vanilla", script, *case[1:]],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90,
    )
    marker = "PASS " + "-".join(case)
    diagnostics = ("ThreadSanitizer:", "AddressSanitizer:", "LeakSanitizer:",
                   "UndefinedBehaviorSanitizer:", "runtime error:")
    if (result.returncode or result.stdout.splitlines().count(marker) != 1
            or any(text in result.stdout for text in diagnostics)):
        sys.stderr.write(result.stdout)
        raise SystemExit("FAIL " + "-".join(case))
    print(marker, flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("rscript", nargs="?", help="Rscript executable to test")
    parser.add_argument("--list", action="store_true", help="print case names without running R")
    args = parser.parse_args()
    if not args.list and not args.rscript:
        parser.error("supply the Rscript executable or use --list")
    for case in cases():
        if args.list:
            print("-".join(case))
        else:
            check(args.rscript, case)


if __name__ == "__main__":
    main()
