#!/usr/bin/env python3
"""Normalize wrk stress-test logs for A/B (before/after) comparison.

Strips volatile values that differ between runs but carry no signal:
file descriptors, uids, timestamps, durations, hex/token-like strings,
paths with IDs, and cJSON key ordering (JSON object keys are sorted).

Usage:
    python normalize_logs.py before.log after.log --out normalized/
    python normalize_logs.py one.log            # prints normalized text to stdout

The script is read-only with respect to its inputs; it only writes files
into the directory given by --out (or stdout when --out is omitted).
"""

import argparse
import json
import re
import sys
from pathlib import Path

# Order matters: more specific patterns first.
REPLACEMENTS = [
    # ISO / common timestamps
    (re.compile(r"\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?"), "<TS>"),
    (re.compile(r"\b\d{1,2}:\d{2}:\d{2}(?:\.\d+)?\b"), "<TIME>"),
    # File descriptors like fd=12 or [fd 12]
    (re.compile(r"(\bfd[ =\[:])(\d+)", re.I), r"\1<FD>"),
    # uid / user id / account id / kingdom id assignments
    (re.compile(r"\b(uid|userid|user_id|accountid|account_id|kingdomid|kingdom_id)\b([ =:])[A-Za-z0-9_]+", re.I), r"\1\2<UID>"),
    # Long hex strings (tokens, hashes)
    (re.compile(r"\b[0-9a-f]{16,}\b", re.I), "<HEX>"),
    # Standalone durations like 12.34s / 500ms
    (re.compile(r"\b\d+(?:\.\d+)?(?:ms|s|us)\b", re.I), "<DUR>"),
    # Trailing numeric-only tokens often are random counters/ports
    (re.compile(r"(\bport[ =:])(\d+)", re.I), r"\1<PORT>"),
]

JSON_LINE_RE = re.compile(r"^\s*[{[]")


def sort_keys(obj):
    """Recursively sort dict keys so cJSON key-order differences vanish."""
    if isinstance(obj, dict):
        return {k: sort_keys(obj[k]) for k in sorted(obj)}
    if isinstance(obj, list):
        return [sort_keys(v) for v in obj]
    return obj


def normalize_line(line):
    stripped = JSON_LINE_RE.match(line)
    if stripped:
        try:
            obj = json.loads(line)
            obj = sort_keys(obj)
            return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":"))
        except (ValueError, json.JSONDecodeError):
            pass
    out = line
    for pattern, repl in REPLACEMENTS:
        out = pattern.sub(repl, out)
    return out.rstrip("\r\n")


def normalize_text(text):
    return "\n".join(normalize_line(line) for line in text.splitlines())


def read_text(path):
    # errors="replace" keeps binary-ish log junk from aborting the run
    return Path(path).read_text(encoding="utf-8", errors="replace")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("inputs", nargs="+", help="one or more log files to normalize")
    parser.add_argument("--out", help="output directory; omit to print each result to stdout")
    args = parser.parse_args(argv)

    out_dir = Path(args.out) if args.out else None
    if out_dir:
        out_dir.mkdir(parents=True, exist_ok=True)

    for path in args.inputs:
        if not Path(path).is_file():
            print(f"[skip] not a file: {path}", file=sys.stderr)
            continue
        normalized = normalize_text(read_text(path))
        if out_dir:
            dest = out_dir / (Path(path).stem + ".normalized.log")
            dest.write_text(normalized + "\n", encoding="utf-8")
            print(f"[ok] {path} -> {dest}", file=sys.stderr)
        else:
            print(f"--- {path} ---")
            print(normalized)


if __name__ == "__main__":
    main()
