#!/usr/bin/env python3
"""Run the native-thread API in existing RStudio and Ark embedding hosts."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile


def environment(rscript, temporary):
    result = subprocess.run(
        [rscript, "--vanilla", "-e", "cat(R.home())"],
        capture_output=True, text=True, check=True,
    )
    rhome = Path(result.stdout.strip())
    native_bin = str(Path(rscript).resolve().parent)
    env = os.environ.copy()
    env.update({
        "R_HOME": str(rhome),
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
    env.setdefault("GLIBC_TUNABLES",
                   "glibc.rtld.optional_static_tls=16384:glibc.rtld.nns=16")
    return env


def check_result(path):
    lines = path.read_text().splitlines()
    if not lines or lines[0] != "EMBED_PASS":
        raise RuntimeError(path.read_text())
    print(*lines)


def test_rstudio(executable, script, env, temporary):
    output = temporary / "rstudio-result.log"
    log = temporary / "rstudio.log"
    setting = dict(env, R_NATIVE_TEST_KIND="rstudio",
                   R_NATIVE_TEST_OUTPUT=str(output))
    with log.open("w") as sink:
        subprocess.run(
            [executable, "--run-script", f"source('{script}')", "--log-stderr=1"],
            cwd=temporary, env=setting, stdout=sink, stderr=subprocess.STDOUT,
            timeout=45, check=True,
        )
    check_result(output)
    print("PASS RStudio session")


def test_ark(executable, script, env, temporary):
    from jupyter_client import BlockingKernelClient
    from jupyter_client.connect import write_connection_file

    output = temporary / "ark-result.log"
    log = temporary / "ark.log"
    connection = str(temporary / "connection.json")
    write_connection_file(connection)
    setting = dict(env, R_NATIVE_TEST_KIND="ark",
                   R_NATIVE_TEST_OUTPUT=str(output),
                   R_NATIVE_TEST_SCRIPT=str(script))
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
            msg = client.execute("source(Sys.getenv('R_NATIVE_TEST_SCRIPT'))")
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("rscript")
    parser.add_argument("--rsession")
    parser.add_argument("--ark")
    args = parser.parse_args()
    if not args.rsession and not args.ark:
        parser.error("provide --rsession or --ark")
    script = Path(__file__).resolve().with_name("embed.R")
    with tempfile.TemporaryDirectory(prefix="r-native-embed-") as path:
        temporary = Path(path)
        env = environment(args.rscript, temporary)
        if args.rsession:
            test_rstudio(args.rsession, script, env, temporary)
        if args.ark:
            test_ark(args.ark, script, env, temporary)


if __name__ == "__main__":
    main()
