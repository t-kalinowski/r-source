"""Capture the selected release and install its package with cached dependencies."""
import os
from pathlib import Path
import subprocess
import sys


def main(ref: str) -> None:
    source = Path(os.environ["SRC"])
    root = Path(os.environ["W"])
    os.chdir(source)
    revision = subprocess.check_output(
        ["git", "rev-parse", "--short=10", ref], text=True
    ).strip()
    study = root / "check-all" / revision
    study.mkdir()
    path = "tools/native-threads/Dockerfile"
    original = subprocess.check_output(["git", "show", f"{ref}:{path}"])
    assert original.endswith(b"FROM scratch\nCOPY --from=build /r-threads.deb /\n")
    assert original.count(b'make -j"$(nproc)"') == 1
    (study / "Dockerfile").write_bytes(
        original.replace(b'make -j"$(nproc)"', b"make -j3")
        + b"COPY --from=build /build /build\nCOPY --from=build /source /source\n"
    )
    (study / "Dockerfile.dockerignore").write_bytes(
        subprocess.check_output(["git", "show", f"{ref}:{path}.dockerignore"])
    )

    runtime = (root / "release-edd2341600/runtime.id").read_text().strip()
    observed = subprocess.check_output(
        ["docker", "image", "inspect", "--format", "{{.Id}}", runtime], text=True
    ).strip()
    assert observed == runtime
    base = f"r-runtime-check:installer-base-{revision}"
    subprocess.run(["docker", "image", "tag", runtime, base], check=True)
    (study / "runtime-base.id").write_text(runtime + "\n")
    (study / "runtime-base.tag").write_text(base + "\n")

    driver = (root / "release-run.sh").read_text()
    original_build = 'docker build -f tools/native-threads/Dockerfile --build-arg "VERSION=0.1.3~pre.$rev" --output "$d/output" . > "$d/build.log" 2>&1'
    capture = '''study="$W/check-all/$rev"
docker build --pull=false -f "$study/Dockerfile" --build-arg "VERSION=0.1.3~pre.$rev" --output "type=tar,dest=$study/export.tar" . > "$d/build.log" 2>&1
tar -C "$study" --no-same-owner --same-permissions -xf "$study/export.tar"
mv "$study/r-threads.deb" "$d/output/"
test -x "$study/build/bin/Rscript"
test -L "$study/source/src/library/Recommended/MASS.tgz"
test ! -e "$study/source/tests/native-thread"
cmp "$study/Dockerfile.dockerignore" tools/native-threads/Dockerfile.dockerignore
'''
    original_runtime = 'docker build --quiet -f tools/native-threads/runtime.Dockerfile "$d/output" > "$d/runtime.id" 2> "$d/runtime.log"'
    replacement = 'docker build --quiet --pull=false --network=none --build-arg CACHED_RUNTIME=' + base + ' -f "$W/final-installer/runtime.Dockerfile" "$d/output" > "$d/runtime.id" 2> "$d/runtime.log"'
    assert driver.count(original_build) == driver.count(original_runtime) == 1
    wrapped = study / "release.sh"
    wrapped.write_text(driver.replace(original_build, capture).replace(original_runtime, replacement))
    os.execl("/bin/bash", "bash", str(wrapped), revision)


if __name__ == "__main__":
    main(sys.argv[1])
