#!/usr/bin/env python3
"""Run the native-thread API in existing RStudio and Ark embedding hosts."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

RUN_PROBE = "source(Sys.getenv('R_NATIVE_TEST_SCRIPT'))"


def environment(rscript: str, temporary: Path) -> dict[str, str]:
    result = subprocess.run(
        [rscript, "--vanilla", "-e", "cat(R.home())"],
        capture_output=True, text=True, check=True,
    )
    rhome = Path(result.stdout.strip())
    native_bin = str(Path(rscript).resolve().parent)
    env = os.environ.copy()
    env.update({
        "R_HOME": str(rhome),
        "R_NATIVE_TEST_HOME": str(rhome),
        "R_NATIVE_TEST_SCRIPT": str(Path(__file__).resolve().with_name("embed.R")),
        "R_SHARE_DIR": str(rhome / "share"),
        "R_INCLUDE_DIR": str(rhome / "include"),
        "R_DOC_DIR": str(rhome / "doc"),
        "RSTUDIO_WHICH_R": str(Path(native_bin) / "R"),
        "LD_LIBRARY_PATH": str(rhome / "lib") + ":" + env.get("LD_LIBRARY_PATH", ""),
        "PATH": native_bin + ":" + env["PATH"],
        "R_ENVIRON_USER": "/dev/null",
        "R_PROFILE_USER": "/dev/null",
        "XDG_CONFIG_HOME": str(temporary / "config"),
        "XDG_CACHE_HOME": str(temporary / "cache"),
        "XDG_DATA_HOME": str(temporary / "data"),
        "XDG_STATE_HOME": str(temporary / "state"),
    })
    return env


def test_load(env: dict[str, str]) -> None:
    # An embedding host can load libR after its own threads have started.
    # Use a fresh loader with the same library search path as the hosts.
    library = Path(env["R_HOME"]) / "lib" / "libR.so"
    subprocess.run(
        [sys.executable, "-c", "import ctypes, sys; ctypes.CDLL(sys.argv[1])", library],
        env=env, check=True,
    )
    print("PASS dynamic loading of libR")


def check_result(path: Path) -> None:
    lines = path.read_text().splitlines()
    if not lines or lines[0] != "EMBED_PASS":
        raise RuntimeError(path.read_text())
    print(*lines)


def test_rstudio(executable: str, env: dict[str, str], temporary: Path) -> None:
    output = temporary / "rstudio-result.log"
    log = temporary / "rstudio.log"
    setting = dict(env, R_NATIVE_TEST_OUTPUT=str(output))
    with log.open("w") as sink:
        subprocess.run(
            [executable, "--run-script", RUN_PROBE, "--log-stderr=1"],
            cwd=temporary, env=setting, stdout=sink, stderr=subprocess.STDOUT,
            timeout=45, check=True,
        )
    check_result(output)
    print("PASS RStudio session")


def test_ark(executable: str, env: dict[str, str], temporary: Path) -> None:
    from jupyter_client import BlockingKernelClient
    from jupyter_client.connect import write_connection_file

    output = temporary / "ark-result.log"
    log = temporary / "ark.log"
    connection = str(temporary / "connection.json")
    write_connection_file(connection)
    setting = dict(env, R_NATIVE_TEST_OUTPUT=str(output))
    with log.open("w") as sink:
        process = subprocess.Popen(
            [executable, "--connection_file", connection],
            cwd=temporary, env=setting, stdout=sink, stderr=subprocess.STDOUT,
        )
        client = BlockingKernelClient(connection_file=connection)
        client.load_connection_file()
        client.start_channels()
        try:
            client.wait_for_ready(timeout=30)
            msg = client.execute(RUN_PROBE)
            while True:
                reply = client.get_shell_msg(timeout=45)
                if reply["parent_header"].get("msg_id") == msg:
                    break
            if reply["content"]["status"] != "ok":
                raise RuntimeError(str(reply["content"]))
            check_result(output)
            print("PASS Positron Ark kernel")
        finally:
            client.stop_channels()
            process.terminate()
            process.wait(timeout=10)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("rscript")
    parser.add_argument("--rsession")
    parser.add_argument("--ark")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="r-native-embed-") as path:
        temporary = Path(path)
        env = environment(args.rscript, temporary)
        test_load(env)
        if args.rsession:
            test_rstudio(args.rsession, env, temporary)
        if args.ark:
            test_ark(args.ark, env, temporary)


if __name__ == "__main__":
    main()
