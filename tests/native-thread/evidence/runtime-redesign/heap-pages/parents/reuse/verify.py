"""Compare linked x86-64 code apart from the three redirected functions' callers."""
from pathlib import Path
import re
import subprocess
import sys

symbols = {"R_live_init_evaluator", "R_live_new_stacks", "R_live_free_stacks"}


def inspect(lib: Path) -> tuple[int, dict[int, str], bytearray]:
    headers = subprocess.check_output(["objdump", "-h", lib], text=True).splitlines()
    section, = [line.split() for line in headers if " .text " in line]
    size, start, offset = (int(section[i], 16) for i in (2, 3, 5))
    with lib.open("rb") as f:
        f.seek(offset)
        code = bytearray(f.read(size))
    assert len(code) == size > 0
    calls = {}
    for function in ("initialize_pool", "worker_main"):
        assembly = subprocess.check_output(["objdump", "-d", "--disassemble=" + function, lib],
                                           text=True)
        for address, symbol in re.findall(r"(?m)^\s*([0-9a-f]+):\s+e8 .*call\s+\w+ <(\w+)>", assembly):
            if symbol.removeprefix("__wrap_") in symbols:
                calls[int(address, 16)] = symbol
    return start, calls, code


original, counter = map(Path, sys.argv[1:])
start, calls, code = inspect(original)
other, redirects, wrapped = inspect(counter)
assert start == other and set(calls.values()) == symbols
assert redirects == {addr: "__wrap_" + name for addr, name in calls.items()}
for address in calls:
    # Skip only the rel32 displacement after a direct call opcode.
    i = address - start + 1
    wrapped[i:i+4] = code[i:i+4]
assert wrapped == code
