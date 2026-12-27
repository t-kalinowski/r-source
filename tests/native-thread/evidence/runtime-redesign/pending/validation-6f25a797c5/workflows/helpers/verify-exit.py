"""Verify standard and custom Unix cleanup and recoverable exits."""
from pathlib import Path
import os
import subprocess
import tempfile

work = Path(os.environ["W"])
study = work / "quit-study"
source = Path(os.environ["SRC"])
rscript = Path(os.environ["B"]) / "bin/Rscript"
env = dict(os.environ, R_LIBS=str(work / "exit-study/lib"), TMPDIR=str(study/"tmp"))

def invoke(args: list[str | Path], cwd: Path, status: int) -> str:
    result = subprocess.run(args, cwd=cwd, capture_output=True, text=True, env=env, timeout=25)
    assert result.returncode == status, (args, result.returncode, result.stdout, result.stderr)
    return result.stdout

for kind in ("standard", "custom"):
    for save in ("yes", "no"):
        for last in (True, False):
            with tempfile.TemporaryDirectory(dir=env["TMPDIR"]) as tmp:
                args = [rscript, "--vanilla", study / "save.R", kind, save, str(last), study / "hook.so"]
                out = invoke(args, Path(tmp), 17)
                assert out == ("hook\n" if kind=="custom" else "") + ("last\n" if last else "") + "exit\n", out
                assert (Path(tmp)/".RData").exists() == (save=="yes")
                if save=="yes":
                    invoke([rscript, "--vanilla", study / "read.R", str(int(last))], Path(tmp), 0)
print("Verified four saves and four unsaved exits under both cleanup hooks")
for _ in range(10):
    invoke(["python3",source/"tests/native-thread/lifecycle.py",rscript,"quit_cancel"],study,0)
print("Ten interrupted interactive exits recovered")
