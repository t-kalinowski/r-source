"""Compare three shared libraries with one worker per fresh R process."""
import argparse
import csv
import os
from pathlib import Path
import resource
import subprocess

here = Path(__file__).resolve().parent
builds = {"first": ("poll", "priority", "apart"),
          "second": ("priority", "apart", "reuse")}
cases = ("queue", "nested", "direct", "loop")
order = ("012", "210", "021", "120", "102", "201")
fields = ("burst_ms", "cpu_ms", "system_ms", "before_vm_kib",
          "after_vm_kib", "peak_vm_kib", "idle_vm_kib", "before_rss_kib",
          "after_rss_kib", "peak_kib", "idle_kib")


def run(series: str, folder: Path, rscript: Path, libraries: list[Path], counts: bool) -> None:
    folder = folder.resolve()
    folder.mkdir()
    rscript = rscript.resolve()
    common = rscript.parents[1] / "lib"
    env = dict(os.environ, TMPDIR=str(folder), OMP_NUM_THREADS="1",
               OPENBLAS_NUM_THREADS="1", R_ENVIRON_USER="/dev/null", R_PROFILE_USER="/dev/null")
    with (here / "queue.patch").open() as patch:
        subprocess.run(["patch", "-s", "-F0", "-o", folder / "queue.R",
                        here.parent / "parents.R"], stdin=patch, check=True)

    rows = []
    for r, sequence in enumerate(order[:2] if counts else order * 2, 1):
        block = cases if r % 2 else cases[::-1]
        for index, case in enumerate(block):
            script = folder / "queue.R" if case == "queue" else here / "serial.R"
            for position, key in enumerate(sequence, 1):
                name = builds[series][int(key)]
                lib = libraries[int(key)].absolute()
                env.update(EXPECTED_LIBR=str(lib / "libR.so"),
                           R_LD_LIBRARY_PATH=f"{lib}:{common}:/usr/local/lib")
                row = dict(series=series, round=r, order=3 * index + position, case=case, build=name)
                path = folder / f"{r}-{case}-{name}.csv"
                with path.open("x") as out, path.with_suffix(".log").open("x") as log:
                    before = resource.getrusage(resource.RUSAGE_CHILDREN).ru_minflt
                    subprocess.run([rscript, "--vanilla", script, case, "1000"], cwd=folder,
                                   env=env, check=True, stdout=out, stderr=log)
                    faults = resource.getrusage(resource.RUSAGE_CHILDREN).ru_minflt - before
                if counts:
                    tag, allocated, released, peak = path.with_suffix(".log").read_text().split()
                    assert tag == "STACKS" and int(allocated) == int(released) >= int(peak) >= 1
                    row.update(allocated=allocated, released=released, extra=int(allocated)-1, peak=peak)
                else:
                    with path.open() as f:
                        result, = csv.DictReader(f)
                    row.update(minflt=faults, **{k: result[k] for k in fields})
                    row["cold_us"] = "" if case == "queue" else result["cold_us"]
                rows.append(row)
    with (folder / ("counts.csv" if counts else "rounds.csv")).open("x") as f:
        writer = csv.DictWriter(f, fieldnames=rows[0], lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("series", choices=builds)
    parser.add_argument("folder", type=Path)
    parser.add_argument("rscript", type=Path)
    parser.add_argument("libraries", nargs=3, type=Path, help="directories containing libR.so")
    parser.add_argument("--counts", action="store_true")
    run(**vars(parser.parse_args()))
