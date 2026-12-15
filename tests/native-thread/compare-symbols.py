#!/usr/bin/env python3
"""Compare the public dynamic symbols of two libR builds."""
import argparse
import json
import subprocess


def exported(path):
    output = subprocess.check_output(
        ["nm", "-D", "--defined-only", "--format=posix", path],
        text=True,
    )
    return {fields[0]: fields[1] for line in output.splitlines()
            if len(fields := line.split()) >= 2}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("upstream_libr")
    parser.add_argument("candidate_libr")
    args = parser.parse_args()
    upstream = exported(args.upstream_libr)
    candidate = exported(args.candidate_libr)
    result = {
        "upstream_count": len(upstream),
        "candidate_count": len(candidate),
        "removed": sorted(upstream.keys() - candidate.keys()),
        "type_changed": {
            name: [upstream[name], candidate[name]]
            for name in sorted(upstream.keys() & candidate.keys())
            if upstream[name] != candidate[name]
        },
        "added": sorted(candidate.keys() - upstream.keys()),
    }
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
