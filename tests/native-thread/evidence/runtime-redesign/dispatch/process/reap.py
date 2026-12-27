"""Run a Linux R fork check and wait for its descendants to exit."""
import ctypes
import os
import signal
import subprocess
import sys


def timed_out(signum: int, frame: object) -> None:
    raise TimeoutError("An R descendant remained after collection and shutdown")


def reap() -> None:
    while True:
        try:
            pid, status = os.waitpid(-1, 0)
        except ChildProcessError:
            return
        print("Reaped an R descendant with status", os.waitstatus_to_exitcode(status))


def run(command: list[str]) -> None:
    # Restrict supervision to this test's own descendants, even if an
    # intermediate R process exits before its grandchild.
    libc = ctypes.CDLL(None, use_errno=True)
    pr_set_child_subreaper = 36
    assert libc.prctl(pr_set_child_subreaper, 1, 0, 0, 0) == 0
    signal.signal(signal.SIGALRM, timed_out)
    p = subprocess.Popen(command, start_new_session=True)
    try:
        rc = p.wait(timeout=90)
        signal.alarm(10)
        reap()
        signal.alarm(0)
        assert rc == 0, rc
    except (TimeoutError, subprocess.TimeoutExpired):
        signal.alarm(0)
        os.killpg(p.pid, signal.SIGKILL)
        p.wait()
        reap()
        raise
    print("All R descendants exited")


if __name__ == "__main__":
    run(sys.argv[1:])
