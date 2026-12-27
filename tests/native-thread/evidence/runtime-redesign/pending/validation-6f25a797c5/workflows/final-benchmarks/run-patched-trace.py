"""Exercise the pending trace patch with the original source locations."""
from pathlib import Path

here = Path(__file__).resolve().parent
name = Path("tests/native-thread/evidence/runtime-redesign/dispatch/trace.py")
source = Path("/home/tomasz/.codex/worktrees/dfc4/r-source") / name
patched = here / "trace-tool" / name
exec(compile(patched.read_bytes(), source, "exec"),
     {"__name__": "__main__", "__file__": str(source)})
