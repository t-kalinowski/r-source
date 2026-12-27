"""Check the captured build, package, installed runtime and completed reports."""
from hashlib import sha256
from io import BytesIO
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile


def manifest(body: bytes) -> dict[str, dict[str, str | int]]:
    result = {}
    with tarfile.open(fileobj=BytesIO(body)) as archive:
        for item in archive:
            path = "/" + item.name.removeprefix("./").lstrip("/")
            record: dict[str, str | int] = dict(mode=item.mode, uid=item.uid, gid=item.gid)
            if item.isdir():
                record["kind"] = "directory"
            elif item.issym():
                record.update(kind="symlink", target=item.linkname)
            else:
                assert item.isfile() or item.islnk(), (path, item.type)
                content = archive.extractfile(item).read()
                record.update(kind="file", size=len(content), sha256=sha256(content).hexdigest())
            assert path not in result, path
            result[path] = record
    return result


def save(path: Path, data: object) -> None:
    path.write_text(json.dumps(data, sort_keys=True, indent=2) + "\n")


def main(ref: str) -> None:
    root = Path(os.environ["W"])
    source = Path(os.environ["SRC"])
    revision = subprocess.check_output(["git", "rev-parse", ref], cwd=source, text=True).strip()
    short = revision[:10]
    release = root / ("release-" + short)
    study = root / "check-all" / short
    replay = root / "compat" / ("compare-" + short)
    out = root / "final-installer" / ("results-" + short)
    assert (release / "revision").read_text().strip() == revision

    installer = release / "output/r-threads.deb"
    installer_digest = sha256(installer.read_bytes()).hexdigest()
    assert installer_digest == (replay / "installer.sha256").read_text().split()[0]
    expected = manifest(subprocess.check_output(["dpkg-deb", "--fsys-tarfile", installer]))
    save(out / "package-manifest.json", expected)
    listing = out / "package-paths"
    listing.write_text("".join(p + "\n" for p in expected))
    runtime = (release / "runtime.id").read_text().strip()
    command = ["docker", "run", "--rm", "--pull=never", "--network=none", "--read-only",
               "--cpuset-cpus=6,7,8", "-v", f"{listing}:/package-paths:ro",
               "--entrypoint", "tar", runtime, "--numeric-owner", "--absolute-names",
               "--no-recursion", "--verbatim-files-from", "-cpf", "-", "-T", "/package-paths"]
    actual = manifest(subprocess.check_output(command))
    save(out / "runtime-manifest.json", actual)
    assert expected == actual
    prefix = "/opt/R/4.6.2-threads"
    scan = command[:command.index("--entrypoint")] + [
        "--entrypoint", "tar", runtime, "--numeric-owner", "--absolute-names", "-cpf", "-", prefix]
    contents = manifest(subprocess.check_output(scan))
    save(out / "runtime-prefix-manifest.json", contents)
    assert contents == {p: r for p, r in expected.items()
                        if p == prefix or p.startswith(prefix + "/")}

    lib = study / "installer/opt/R/4.6.2-threads/lib/R/lib/libR.so"
    tls, = [line.split() for line in subprocess.check_output(
        ["readelf", "--wide", "--program-headers", lib], text=True).splitlines()
        if line.split()[:1] == ["TLS"]]
    assert int(tls[5], 16) == 144, tls
    text = (study / "build.text").read_bytes()
    assert text == (study / "installed.text").read_bytes() == (study / "after.text").read_bytes()

    installed_headers = lib.parent.parent / "include"
    headers = {p.relative_to(installed_headers): p.read_bytes()
               for p in installed_headers.rglob("*") if p.is_file()}
    assert len(headers) == 42
    generated = {Path(p) for p in ("Rconfig.h", "Rmath.h", "Rversion.h")}
    for name, content in headers.items():
        folder = "build" if name in generated else "source"
        assert content == (study / folder / "src/include" / name).read_bytes(), name
    stock_dir = root / "compat/stock/opt/R/4.6.2/lib/R/include"
    stock = {p.relative_to(stock_dir): p.read_bytes()
             for p in stock_dir.rglob("*") if p.is_file()}
    assert stock.keys() == headers.keys()
    different = sorted(str(p) for p in stock if stock[p] != headers[p])
    assert different == ["Rversion.h"], different

    suite = (release / "full-suite/suite.log").read_text().splitlines()
    assert len([line for line in suite if line.startswith("PASS ")]) == 137
    statuses = dict(line.split("\t", 1) for line in (study / "status.tsv").read_text().splitlines())
    assert len(statuses) == 29 and set(statuses.values()) == {"Status: OK"}
    symbols = (replay / "symbols.log").read_text().splitlines()
    for phrase in ("Added []", "Missing []", "Changed type, binding or visibility []"):
        assert phrase in symbols
    result = dict(revision=revision, installer_sha256=installer_digest, runtime_image=runtime,
                  package_entries=len(expected), regular_files=sum(r["kind"] == "file" for r in expected.values()),
                  text_sha256=sha256(text).hexdigest(), static_tls_bytes=144,
                  public_headers=42, stock_header_metadata_differences=different,
                  installed_suite=137, upstream_packages=29)
    save(out / "checks.json", result)
    print(json.dumps(result, sort_keys=True, indent=2))


if __name__ == "__main__":
    main(sys.argv[1])
