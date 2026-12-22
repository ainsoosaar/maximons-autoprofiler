#!/usr/bin/env python3
"""LLM+ night-model installer: download -> verify -> register in Ollama.

Reads models.lock.json (written by model_picker.py --write-lock),
downloads the chosen GGUF only after explicit consent, verifies its
SHA-256 against the lock, and registers it in Ollama under the
qwen-night alias the contour's night config already points to.
Rotation then needs no config edits: smart-auto at night answers
with whatever model the lock chose for this hardware.

Safety rules (docs/hugging-bay-integration.md):
  - nothing downloads without consent (--yes or interactive prompt);
  - hash mismatch -> file is quarantined, never registered;
  - the previous qwen-night is kept as qwen-night-prev for rollback;
  - Ollama missing -> stop with instructions, install nothing.

Usage:
  python3 model_install.py                 # uses ./models.lock.json
  python3 model_install.py --lock contour/models.lock.json --yes
  python3 model_install.py --dry-run       # show the plan, touch nothing

Stdlib only.
"""

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import urllib.request

ALIAS = "qwen-night"
PREV_ALIAS = "qwen-night-prev"
NUM_CTX = 4096


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url, dest):
    part = dest + ".part"
    req = urllib.request.Request(url, headers={"User-Agent": "llm-plus-model-install/1.0"})
    with urllib.request.urlopen(req, timeout=60) as resp, open(part, "wb") as out:
        total = int(resp.headers.get("Content-Length") or 0)
        done = 0
        while True:
            chunk = resp.read(1024 * 1024)
            if not chunk:
                break
            out.write(chunk)
            done += len(chunk)
            if total:
                print(f"\r  {done / 1024**3:.2f} / {total / 1024**3:.2f} GB "
                      f"({done * 100 // total}%)", end="", flush=True)
    print()
    os.replace(part, dest)


def ollama(*args, **kw):
    return subprocess.run(["ollama", *args], capture_output=True, text=True, **kw)


def alias_exists(name):
    res = ollama("list")
    return res.returncode == 0 and any(
        line.split()[0].split(":")[0] == name
        for line in res.stdout.splitlines()[1:] if line.split())


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--lock", default="models.lock.json")
    ap.add_argument("--models-dir", default=os.path.join("contour", "models"))
    ap.add_argument("--yes", action="store_true", help="consent to download")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args(argv)

    try:
        with open(args.lock, encoding="utf-8") as fh:
            lock = json.load(fh)
    except OSError as exc:
        print(f"Cannot read {args.lock} ({exc}). Run model_picker.py "
              "--write-lock first.", file=sys.stderr)
        return 2
    chosen = lock.get("chosen")
    if not chosen or not chosen.get("download_url") or not chosen.get("sha256"):
        print("Lock has no chosen model with download_url+sha256. "
              "Re-run model_picker.py --write-lock.", file=sys.stderr)
        return 2

    dest = os.path.join(args.models_dir, chosen["file"])
    print(f"Chosen: {chosen['repo']} [{chosen.get('license')}]")
    print(f"  file: {chosen['file']} — {chosen.get('size_gb')} GB")
    print(f"  from: {chosen['download_url']}")
    print(f"  sha256 (lock): {chosen['sha256']}")
    print(f"  will register in Ollama as: {ALIAS} (num_ctx {NUM_CTX}), "
          f"previous kept as {PREV_ALIAS}")
    if args.dry_run:
        print("Dry run: nothing downloaded, nothing registered.")
        return 0

    if not shutil.which("ollama"):
        print("Ollama not found in PATH. Install it from "
              "https://ollama.com/download, then re-run. "
              "Nothing was downloaded.", file=sys.stderr)
        return 2

    if os.path.exists(dest) and sha256_of(dest) == chosen["sha256"]:
        print("File already present and hash matches — skipping download.")
    else:
        if not args.yes:
            answer = input(f"Download {chosen.get('size_gb')} GB now? [y/N] ")
            if answer.strip().lower() not in ("y", "yes"):
                print("Cancelled. Nothing downloaded.")
                return 1
        os.makedirs(args.models_dir, exist_ok=True)
        print("Downloading...")
        download(chosen["download_url"], dest)
        digest = sha256_of(dest)
        if digest != chosen["sha256"]:
            quarantine = dest + ".bad-hash"
            os.replace(dest, quarantine)
            print(f"SHA-256 MISMATCH: got {digest}. File quarantined as "
                  f"{quarantine} and NOT registered. Re-download from a "
                  "trusted mirror or pick another model.", file=sys.stderr)
            return 3
        print("SHA-256 verified.")

    if alias_exists(ALIAS):
        ollama("cp", ALIAS, PREV_ALIAS)
        print(f"Previous {ALIAS} kept as {PREV_ALIAS} (rollback: "
              f"ollama cp {PREV_ALIAS} {ALIAS}).")

    modelfile = os.path.join(args.models_dir, "Modelfile.qwen-night")
    with open(modelfile, "w", encoding="utf-8") as fh:
        fh.write(f"FROM {os.path.abspath(dest)}\nPARAMETER num_ctx {NUM_CTX}\n")
    res = ollama("create", ALIAS, "-f", modelfile)
    if res.returncode != 0:
        print(f"ollama create failed: {res.stderr.strip()}", file=sys.stderr)
        return 4
    print(f"Registered {ALIAS} -> {chosen['repo']}. "
          "Night mode (smart-auto) will use it on next start; "
          "smoke-test with: ollama run qwen-night \"ping\"")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
