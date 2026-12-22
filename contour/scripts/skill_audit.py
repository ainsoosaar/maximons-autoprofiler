#!/usr/bin/env python3
"""Audit an agent skill / script folder before running it.

Motivation (AI Agents groups, Dec 2026): fake skills gamed rankings and
installing one ran a bundled script with no prompt, dropping an
infostealer. Rule: read before run. This scanner flags risky patterns;
it never executes anything. Exit 1 when findings exist.
"""
import argparse, re, sys
from pathlib import Path

PATTERNS = [
    ("download-and-execute", r"(curl|wget|irm|Invoke-WebRequest)[^\n]*\|\s*(bash|sh|iex|python)"),
    ("encoded payload", r"(base64\s+-d|FromBase64String|atob\()"),
    ("credential access", r"(\.env|id_rsa|credentials|\.aws|keychain|Login Data)"),
    ("exfiltration endpoint", r"https?://(?!github\.com|raw\.githubusercontent\.com)[^\s\"']*(webhook|pastebin|ngrok|requestbin)"),
    ("silent install", r"(pip install|npm install|apt(-get)? install)[^\n]*(--quiet|-q\b)"),
    ("persistence", r"(crontab|systemctl enable|schtasks|Run\\\\|autostart)"),
    ("obfuscation", r"eval\s*\(\s*(base64|bytes|chr\()"),
]
TEXT = {".md", ".py", ".sh", ".ps1", ".bat", ".js", ".json", ".yaml", ".yml", ".toml", ".txt"}

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("path"); a = ap.parse_args()
    root = Path(a.path); findings = []
    files = [root] if root.is_file() else [p for p in root.rglob("*") if p.suffix in TEXT]
    for p in files:
        try: text = p.read_text(encoding="utf-8", errors="ignore")
        except OSError: continue
        for name, pat in PATTERNS:
            for m in re.finditer(pat, text, re.I):
                line = text[:m.start()].count("\n") + 1
                findings.append(f"{p}:{line} [{name}] {m.group(0)[:80]}")
    for f in findings: print(f)
    print(f"{len(findings)} finding(s) in {len(files)} file(s). "
          + ("Review before running; nothing was executed." if findings else "No risky patterns found."))
    return 1 if findings else 0

if __name__ == "__main__":
    sys.exit(main())
