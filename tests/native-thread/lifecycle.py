#!/usr/bin/env python3
"""Bounded Linux lifecycle tests for the experimental native-thread R build.

Usage: python3 lifecycle.py /path/to/Rscript [scenario ...]
The driver sends SIGINT to the interpreter process and observes the native
completion pipe through /proc. Every child has its own process group and a
timeout; a failed infinite-loop test cannot leave a running interpreter behind.
"""

import os
from pathlib import Path
import select
import selectors
import signal
import subprocess
import sys
import tempfile
import time


SCENARIOS = (
    "environment", "resize", "cancellation", "quit_cancel", "shutdown", "live_shutdown",
    "promoted_shutdown", "host_shutdown", "host_promoted_shutdown", "interrupt_select",
    "live_select", "argument_select", "interrupt_callback", "interrupt_nested", "interrupt_wait",
    "notification", "fork", "vector_limit", "node_limit", "gc_inhibited",
)


def run(rscript: str, scenario: str, tmpdir: str, timeout: int = 25) -> None:
    program = Path(__file__).with_suffix(".R")
    if scenario == "quit_cancel":
        command = [str(Path(rscript).with_name("R")), "--vanilla", "--no-echo",
                   "--no-readline", "--interactive"]
    else:
        command = [rscript, "--vanilla", str(program), scenario]
    process = subprocess.Popen(
        command,
        env=dict(os.environ, TMPDIR=tmpdir),
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        start_new_session=True,
    )
    selector = selectors.DefaultSelector()
    selector.register(process.stdout, selectors.EVENT_READ)
    selector.register(process.stderr, selectors.EVENT_READ)
    deadline = time.monotonic() + timeout
    output = bytearray()
    diagnostics = bytearray()
    buffered = bytearray()
    notification_fd = None
    completion: Path | None = None
    notified = False
    try:
        if scenario == "quit_cancel":
            process.stdin.write(program.with_name("quit-cancel.R").read_bytes())
            process.stdin.close()
        while selector.get_map():
            now = time.monotonic()
            if now > deadline:
                raise RuntimeError(f"{scenario} timed out after {timeout}s")
            if completion is not None:
                # The future's eventfd stays readable until the handle
                # dies. Interrupt the blocked session only after delivery.
                info = dict(line.split(":", 1) for line in completion.read_text().splitlines())
                if int(info["eventfd-count"], 16):
                    os.kill(process.pid, signal.SIGINT)
                    completion = None
            if notification_fd is not None and not notified:
                readable, _, _ = select.select([notification_fd], [], [], 0)
                if readable:
                    process.stdin.write(b"resume\n")
                    process.stdin.flush()
                    notified = True
            for key, _ in selector.select(0.05):
                chunk = os.read(key.fd, 65536)
                if not chunk:
                    selector.unregister(key.fileobj)
                    continue
                # R can write a marker in parts while a worker reports a
                # diagnostic. Only stdout carries the control protocol.
                if key.fileobj is process.stderr:
                    diagnostics.extend(chunk)
                    continue
                output.extend(chunk)
                buffered.extend(chunk)
                while b"\n" in buffered:
                    line, _, rest = buffered.partition(b"\n")
                    buffered[:] = rest
                    if line == b"SIGNAL_READY":
                        os.kill(process.pid, signal.SIGINT)
                    if line.startswith(b"COMPLETION_FD="):
                        fd = int(line.split(b"=", 1)[1])
                        completion = Path(f"/proc/{process.pid}/fdinfo/{fd}")
                    if line.startswith(b"NOTIFICATION_FD="):
                        fd = int(line.split(b"=", 1)[1])
                        notification_fd = os.open(
                            f"/proc/{process.pid}/fd/{fd}", os.O_RDONLY | os.O_NONBLOCK
                        )
        status = process.wait(timeout=max(0.1, deadline - time.monotonic()))
        message = output.decode(errors="replace")
        if scenario in ("vector_limit", "node_limit"):
            kind = "vector" if scenario == "vector_limit" else "cons"
            if f"Recovered from {scenario}\n" not in message:
                raise RuntimeError(f"{scenario}: did not recover from the first error\n{message}")
            if status != 1 or f"{kind} memory limit of ".encode() not in diagnostics:
                raise RuntimeError(f"{scenario}: expected a memory-limit error, got {status}\n{message}")
            print(f"PASS {scenario}")
            return
        if status != 0:
            raise RuntimeError(f"{scenario}: R exited with {status}\n{message}")
        if scenario != "shutdown" and f"PASS {scenario}\n" not in message:
            raise RuntimeError(f"{scenario}: missing completion marker\n{message}")
        if scenario == "notification" and not notified:
            raise RuntimeError("completion pipe never became readable")
        print(message, end="")
        if scenario == "shutdown":
            print("PASS shutdown")
    except BaseException:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
        if output:
            print(output.decode(errors="replace"), end="", file=sys.stderr)
        raise
    finally:
        if diagnostics:
            print(diagnostics.decode(errors="replace"), end="", file=sys.stderr)
        if notification_fd is not None:
            os.close(notification_fd)
        selector.close()
        process.stdin.close()
        process.stdout.close()
        process.stderr.close()


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("usage: lifecycle.py /path/to/Rscript [scenario ...]")
    for selected in sys.argv[2:] or SCENARIOS:
        if selected not in SCENARIOS:
            sys.exit(f"unknown scenario: {selected}")
        with tempfile.TemporaryDirectory() as tmpdir:
            run(sys.argv[1], selected, tmpdir)
            leftovers = list(Path(tmpdir).iterdir())
            if leftovers:
                raise RuntimeError(f"{selected} leaked temporary files {leftovers}")
