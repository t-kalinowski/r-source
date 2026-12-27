"""Verify the saved trial data without building libraries or running R."""
from hashlib import sha256
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parent


def run(args: list[str], folder: str = '.') -> None:
    subprocess.run([sys.executable, '-B', *args], cwd=root / folder, check=True)


def main() -> None:
    lines = (root / 'SHA256SUMS').read_text().splitlines()
    for line in lines:
        digest, filename = line.split('  ', 1)
        assert sha256((root / filename).read_bytes()).hexdigest() == digest, filename
    print('Verified', len(lines), 'file digests', flush=True)
    for label in ('one', 'six', 'pick-one', 'pick-six'):
        run(['operations/verify.py', 'single-cpu/' + label])
        run(['single-cpu/contrasts.py', 'single-cpu/' + label])
    run(['verify.py'], 'invocation')
    run(['operations/verify.py', 'invocation/ordinary'])
    run(['verify.py'], 'indexing')
    run(['operations/verify.py', 'indexing/ordinary'])
    run(['verify.py', 'baseline'], 'spacing')
    summary = subprocess.check_output([sys.executable, '-B', 'summary.py'], cwd=root / 'mutex')
    assert summary == (root / 'mutex/summary.csv').read_bytes()
    print('Verified mutex per-process medians and all copied trial summaries', flush=True)


if __name__ == '__main__':
    main()
