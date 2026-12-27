"""Keep the incoming [[ call record, thread total and annotated symbol rows."""
from pathlib import Path
import re
import sys

symbols = {"do_subset2", "R_DispatchOrEvalSP", "do_subset2_dflt",
           "Rf_evalListKeepMissing", "CONS_NR", "R_forceAndCall"}


def records(raw: Path, obj: str) -> str:
    text = raw.read_text()
    report = Path(str(raw) + ".inclusive").read_text()
    assert f"[{obj}]" in report
    result = re.findall(r"^(?:creator|thread|events|totals): .+$", text, re.MULTILINE)
    # A function's first occurrence declares its compressed number.
    ids = re.findall(r"^c?fn=\((\d+)\) do_subset2$", text, re.MULTILINE)
    if ids:
        ident, = ids
        result.append(f"fn=({ident}) do_subset2")
        calls = re.findall(rf"^cfn=\({ident}\)(?: do_subset2)?\ncalls=.*\n.*$", text, re.MULTILINE)
        assert calls
        result.extend(re.sub(r" +\n", "\n", record) for record in calls)
    result.append("Annotated")
    for line in report.splitlines():
        fields = line.split(maxsplit=2)
        if fields[1:] == ["PROGRAM", "TOTALS"]:
            result.append(line)
        elif len(fields) > 1 and fields[1].split(":")[-1] in symbols:
            if len(fields) == 3:
                assert fields[2] == f"[{obj}]"
            # Source prefixes and loaded library locations are machine-specific.
            unit = fields[1].split("/src/")[-1].removeprefix("src/")
            suffix = " [libR.so]" if len(fields) == 3 else ""
            result.append(f"{fields[0]}  src/{unit}{suffix}")
    return "\n".join(result) + "\n"


if __name__ == "__main__":
    raw, obj = sys.argv[1:]
    print(records(Path(raw), obj), end="")
