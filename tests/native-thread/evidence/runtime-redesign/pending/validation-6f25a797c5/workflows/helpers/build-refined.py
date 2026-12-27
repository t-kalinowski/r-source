"""Record and verify shared build inputs before and after the paired measurements."""
from hashlib import sha256
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile

root = Path(os.environ["W"])
builds = [("stock", "e85781e32c", Path(os.environ["STOCK"])),
          ("baseline", "e898f6b99e", Path(os.environ["BASE"])),
          ("previous", "a10bc7ef5e", Path(os.environ["OLD"])),
          ("verified", "1370f9facd", root / "verified"),
          ("selected", "edd2341600", root / "selected"),
          ("candidate", (root / "final-rev").read_text().strip(), Path(os.environ["B"]))]
def output(*args: str | Path) -> str:
    return subprocess.check_output(args, text=True).strip()
def text_sha(path: Path) -> str:
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        target = Path(tmp) / "code"
        subprocess.run(["objcopy", "-O", "binary", "--only-section=.text", path, target], check=True)
        code = target.read_bytes()
        assert code
        return sha256(code).hexdigest()

records = {}
for name, prefix, build in builds:
    flags = ["CC", "CFLAGS", "CXX", "FC", "FFLAGS", "LDFLAGS", "BLAS_LIBS"]
    settings = {}
    for line in (build / "Makeconf").read_text().splitlines():
        key, _, value = line.partition(" = ")
        if key in flags:
            settings[key] = value.strip()
    assert len(settings) == len(flags)
    settings["configure"] = output(build / "config.status", "--config")
    if name != "stock":
        assert settings == reference
    else:
        reference = settings
    hashes = {p: text_sha(build / p) for p in ("bin/exec/R","lib/libR.so","lib/libRblas.so","lib/libRlapack.so")}
    records[name] = {"revision": output("git","rev-parse",prefix), "text_sha256": hashes}
for library in ("lib/libRblas.so","lib/libRlapack.so"):
    assert len({r["text_sha256"][library] for r in records.values()}) == 1, library
assert len({r["text_sha256"]["lib/libR.so"] for r in records.values()}) == len(builds)
label = Path(os.environ["B"]).name
assert sha256((root / "build-identity" / (label + ".text")).read_bytes()).hexdigest() == records["candidate"]["text_sha256"]["lib/libR.so"]
topology = output("lscpu", "-p=cpu,core,socket").splitlines()
topology = [list(map(int,x.split(","))) for x in topology if not x.startswith("#")]
assert topology[:6] == [[i,i,0] for i in range(6)]
summary = dict(flags=reference, gcc=output("gcc","-dumpfullversion"), gfortran=output("gfortran","-dumpfullversion"),
               libc=output("getconf","GNU_LIBC_VERSION"), logical_cpu_core_socket=topology, builds=records)
path = root / "build-identity" / (label + "-" + sys.argv[1] + ".json")
with path.open("x") as f:
    json.dump(summary,f,indent=2)
    f.write("\n")
print(path)
print("Six matched builds and distinct interpreters. Identical BLAS and LAPACK text.")
