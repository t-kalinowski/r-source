"""Check Shiny and Plumber progress alongside a cancellable HTTP request."""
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
            assert response(request(port, "/cancel")) is True
            assert "cancelled" in response(busy, 409)
            server.stdin.close()  # signal shutdown after receiving the last response
            assert server.wait(timeout=15) == 0
        finally:
            if server.poll() is None:
                server.kill()
    print("PASS Shiny task, concurrent HTTP requests and cancellation in one R process")


if __name__ == "__main__":
    main(sys.argv[1])
