"""Exercise queued Shiny work and simultaneous HTTP requests in one process."""
from http.client import HTTPConnection
import json
from pathlib import Path
import subprocess
import sys


def request(port: int, path: str) -> HTTPConnection:
    client = HTTPConnection("127.0.0.1", port, timeout=15)
    client.request("GET", path)
    return client


def response(client: HTTPConnection, status: int = 200) -> object:
    reply = client.getresponse()
    body = reply.read()
    client.close()
    assert reply.status == status, (reply.status, body)
    return json.loads(body)


def burst(server: subprocess.Popen[str], port: int, pid: int, start: int, size: int) -> None:
    # Occupy every worker before opening requests. The control routes and
    # event-loop markers remain usable even with a full work queue.
    assert response(request(port, f"/hold?n={size}&start={start}")) is True
    jobs = {i: request(port, f"/work?n={i}") for i in range(start, start + size)}
    assert server.stdout.readline().strip() == "QUEUED"
    # Four blockers, two Shiny jobs, and a pair of inputs plus a dependent
    # result for every request. None of this work could have finished yet.
    usage = response(request(port, "/release"))
    assert usage == {"pending": 6 + 3 * size, "snapshot_bytes": 8 * 1024**2}, usage
    for i, client in reversed(jobs.items()):
        if i % 11 == 0:
            assert response(client, 422) == {"id": i, "error": "bad observation"}
        else:
            assert response(client) == {"pid": pid, "id": i, "value": 4 * i + 1,
                                        "via_hook": i + 1}
    assert server.stdout.readline().strip() == f"SHINY {start * start} row-{start}"


def main(rscript: str) -> None:
    script = Path(__file__).with_name("server.R")
    with subprocess.Popen([rscript, "--vanilla", str(script)],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as server:
        try:
            marker, port, pid = server.stdout.readline().split()
            assert marker == "READY"
            port = int(port)
            busy = request(port, "/busy")
            assert server.stdout.readline().strip() == "BUSY"
            assert server.stdout.readline().strip() == "SHINY"
            square = response(request(port, "/square?n=7"))
            assert square == {"pid": int(pid), "value": 49}, square
            direct = {i: request(port, f"/live?id={i}") for i in range(1, 33)}
            for i, client in reversed(direct.items()):
                assert response(client) == {"id": i, "total": 2 * i, "via_hook": i + 1}
            size = 32
            for start in range(1, 385, size):
                burst(server, port, int(pid), start, size)
            assert response(request(port, "/cancel")) is True
            assert "cancelled" in response(busy, 409)
            server.stdin.close()  # signal shutdown after receiving the last response
            assert server.wait(timeout=15) == 0
        finally:
            if server.poll() is None:
                server.kill()
    print("PASS 32 direct and 384 snapshot HTTP jobs, hooks, Shiny tasks and renderers, one 8 MiB snapshot,"
          " errors and cancellation")


if __name__ == "__main__":
    main(sys.argv[1])
