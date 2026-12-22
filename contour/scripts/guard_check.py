#!/usr/bin/env python3
"""LLM+ guard layer: check untrusted text before it reaches smart-auto.

Two local, optional models sit in front of the contour (see
docs/guard-layer.md):
  - ArsGuard (MIT, EN/ES/RU) — prompt-injection detector;
  - PII Detector (MIT, EN) — 17 types of personal data incl. secrets.

This script works without them too: a regex baseline catches the
structured secrets (API keys, emails, IPs, cards) and says plainly
that the neural checks are not installed. Nothing leaves the machine.

Usage:
  echo "text" | python3 guard_check.py
  python3 guard_check.py --file page.txt --redact
Exit codes: 0 clean, 1 findings, 2 usage/IO error.
"""

import argparse
import json
import re
import sys

PATTERNS = {
    "SECRET": re.compile(
        r"\b(?:sk-[A-Za-z0-9_-]{16,}|ghp_[A-Za-z0-9]{20,}|"
        r"AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{10,})\b"),
    "EMAIL": re.compile(r"\b[\w.+-]+@[\w-]+\.[\w.]+\b"),
    "IP_ADDRESS": re.compile(r"\b(?:\d{1,3}\.){3}\d{1,3}\b"),
    "CREDIT_CARD": re.compile(r"\b(?:\d[ -]?){13,16}\b"),
    "PHONE": re.compile(r"(?<!\d)\+?\d[\d ()-]{8,}\d(?!\d)"),
}


def regex_findings(text):
    found = []
    for kind, rx in PATTERNS.items():
        for m in rx.finditer(text):
            found.append({"type": kind, "start": m.start(), "end": m.end(),
                          "source": "regex-baseline"})
    return sorted(found, key=lambda f: f["start"])


def arsguard_verdict(text):
    """None if ArsGuard is not installed; else True=injection."""
    try:
        from arsguard import Guard  # type: ignore
    except ImportError:
        return None
    result = Guard().check(text)
    label = str(getattr(result, "label", result)).upper()
    return "INJECTION" in label


def redact(text, findings):
    out, last = [], 0
    for f in findings:
        if f["start"] < last:
            continue
        out.append(text[last:f["start"]])
        out.append(f"[{f['type']}]")
        last = f["end"]
    out.append(text[last:])
    return "".join(out)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--file", help="read text from file instead of stdin")
    ap.add_argument("--redact", action="store_true",
                    help="print text with findings replaced by [TYPE]")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)

    try:
        text = open(args.file, encoding="utf-8").read() if args.file \
            else sys.stdin.read()
    except OSError as exc:
        print(f"Cannot read input: {exc}", file=sys.stderr)
        return 2

    findings = regex_findings(text)
    injection = arsguard_verdict(text)
    report = {
        "injection": injection,  # null = ArsGuard not installed
        "findings": findings,
        "neural_pii": "not installed (regex baseline only); "
                      "see docs/guard-layer.md",
    }
    if args.redact:
        print(redact(text, findings))
    elif args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        if injection is None:
            print("ArsGuard: not installed — injection check skipped "
                  "(pip install arsguard, MIT, ~1.1 GB weights).")
        else:
            print(f"ArsGuard: {'INJECTION' if injection else 'SAFE'}")
        if findings:
            kinds = sorted({f['type'] for f in findings})
            print(f"PII/secrets (regex baseline): {len(findings)} "
                  f"finding(s): {', '.join(kinds)}")
        else:
            print("PII/secrets (regex baseline): clean")
    return 1 if (injection or findings) else 0


if __name__ == "__main__":
    raise SystemExit(main())
