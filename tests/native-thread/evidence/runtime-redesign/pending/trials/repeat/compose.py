"""Build an integrated library, then change only scalar extraction."""
import csv
from hashlib import sha256
import os
from pathlib import Path
import subprocess

root = Path(os.environ["W"])
src = root / "combined-source"
study = root / "repeat-cost"
path = study / "build/selected"
selected = study / "selected"
units = "threads apply live errors memory envir sys-std subset".split()
old = "068785bb5a"

def git(*args: str) -> bytes:
    return subprocess.check_output(["git", *args], cwd=src)

assert not git("status", "--porcelain")
rev = git("rev-parse", "HEAD").decode().strip()
(study/"revision").write_text(rev+"\n")
files = git("diff", "--name-only", old, rev, "--", "src/main", "src/include", "src/unix").decode().splitlines()
assert set(files) == {"src/main/"+u+".c" for u in units[:-2]} | {"src/include/Rlivecontext.h", "src/unix/sys-std.c"}
for key in ("current", "fast"):
    dest = study / key
    for name in files:
        f = dest/name
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_bytes(git("show", rev+":"+name))
name = "src/main/subset.c"
(study / "fast" / name).write_bytes(git("show", rev+":"+name))
subprocess.run(["git", "apply", "--whitespace=error", root/"design-projection/fast.patch"],
               cwd=study/"fast", check=True)
assert (study/"fast"/name).read_bytes() == (root/"design-projection/fast"/name).read_bytes()
subprocess.run(["python3","-B",root/"overlay-c.py",study/"build","--tags","selected",
                "--units",*units,"--trials",study/"current",study/"fast"], check=True)
selected.mkdir()
with (path/"identity.csv").open() as fp:
    baseline,control,fast=csv.DictReader(fp)
assert [x["name"] for x in (baseline,control,fast)] == ["control","current","fast"]
assert [k for k in control if control[k] != fast[k]] == ["name","text_sha256","subset"]
for key in ["Rlivecontext.h", *units]:
    filename = next(f for f in [*files, name] if Path(f).name == key or Path(f).stem == key)
    assert control[key] == sha256(git("show", rev+":"+filename)).hexdigest()
    if key != "subset" and not key.endswith(".h"):
        assert (path / "current" / (key+".o")).read_bytes() == (path / "fast" / (key+".o")).read_bytes()
for key, alias in [("current","control"),("fast","fast")]:
    (selected/alias).symlink_to(path/key, target_is_directory=True)
control["name"]="control"
with (selected/"identity.csv").open("x") as fp:
    w = csv.DictWriter(fp, fieldnames=list(control), lineterminator="\n")
    w.writeheader()
    w.writerows((control,fast))
print(rev)
