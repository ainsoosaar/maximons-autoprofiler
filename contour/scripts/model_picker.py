#!/usr/bin/env python3
"""LLM+ model rotation picker (Hugging Bay hardware filter).

Models change, close, and turn paid; user hardware differs. This tool
turns an AutoProfiler hardware profile into a short, honest list of
local models that fit the machine, using the public Hugging Bay
catalog API (https://huggingbay.xyz, no key needed for discovery).

It never downloads anything. It prints candidates with size, license
and SHA-256, applies local sanity filters on top of the catalog's
hardware fit, and can write models.lock.json — the rotation registry
the contour keeps next to its configs, so a model that disappears
from a catalog is replaced deliberately, not silently.

Usage:
  python3 model_picker.py --profile hardware_profile.json --task coding
  python3 model_picker.py --ram-gb 8 --vram-gb 4 --task coding
  python3 model_picker.py --ram-gb 16 --task chat --write-lock

Stdlib only. See docs/hugging-bay-integration.md.
"""

import argparse
import json
import sys
import urllib.parse
import urllib.request

API = "https://huggingbay.xyz/api/agents/find-runnable"
# Licenses we accept for the night model without extra review.
LICENSE_ALLOWLIST = {"apache-2.0", "mit", "bsd-3-clause", "bsd-2-clause"}
# A GGUF smaller than this is almost certainly not a usable chat/coder
# model (tokenizer/config-only artifact); the catalog sometimes lists
# such files as the "recommended" one.
MIN_FILE_BYTES = 300 * 1024 * 1024


def hardware_preset(ram_gb, vram_gb, gpu_name):
    """Map measured hardware to a Hugging Bay preset / free text."""
    name = (gpu_name or "").lower()
    if "apple" in name or name.startswith("m1") or name.startswith("m2") \
            or name.startswith("m3") or name.startswith("m4"):
        return f"apple-m-{int(ram_gb)}" if ram_gb else "apple-m-16"
    if vram_gb and vram_gb >= 20:
        return "rtx4090-24"
    if vram_gb and vram_gb >= 11:
        return "rtx3060-12"
    if vram_gb and vram_gb >= 7:
        return "rtx3070-8"
    if ram_gb and ram_gb >= 24:
        return "16gb-laptop"
    if ram_gb and ram_gb >= 12:
        return "16gb-laptop"
    if ram_gb:
        return "8gb-laptop"
    return "cpu-only"


def load_profile(path):
    with open(path, encoding="utf-8") as fh:
        profile = json.load(fh)
    gpu = profile.get("gpu") or {}
    return {
        "ram_gb": profile.get("ram_gb"),
        "vram_gb": profile.get("vram_gb"),
        "gpu_name": gpu.get("name") if isinstance(gpu, dict) else None,
    }


def fetch_candidates(task, preset, ram_gb, limit):
    # Note: the catalog's ramGb parameter rejected valid values with
    # HTTP 400 when tested 2026-12-22; the hardware preset carries
    # the fit, and we re-check sizes against real RAM locally below.
    params = {"task": task, "hardware": preset, "limit": limit}
    url = API + "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, headers={"User-Agent": "llm-plus-model-picker/1.0"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def candidate_rows(payload, ram_gb, vram_gb):
    """Flatten recommendation+alternatives, apply local sanity filters."""
    items = []
    rec = payload.get("recommendation")
    if rec:
        items.append(rec)
    items.extend(payload.get("alternatives") or [])
    budget_gb = max(vram_gb or 0, (ram_gb or 0) * 0.7) or None
    rows = []
    for item in items:
        mem = item.get("memory") or {}
        f = mem.get("recommendedFile") or {}
        size = f.get("sizeBytes") or 0
        license_id = (item.get("license") or "").lower()
        warnings = []
        if size and size < MIN_FILE_BYTES:
            warnings.append("file suspiciously small — likely not a full model")
        if license_id not in LICENSE_ALLOWLIST:
            warnings.append(f"license '{license_id or 'unknown'}' needs manual review")
        if budget_gb and size > budget_gb * 1024**3:
            warnings.append("file larger than the memory budget")
        if not item.get("downloadReady"):
            warnings.append("catalog does not mark it download-ready")
        rows.append({
            "repo": item.get("repo"),
            "type": item.get("type"),
            "license": license_id or None,
            "file": f.get("path"),
            "size_gb": round(size / 1024**3, 2) if size else None,
            "sha256": f.get("sha256"),
            "download_url": f.get("downloadUrl"),
            "warnings": warnings,
        })
    # Clean candidates first, then by size descending (bigger usually
    # means a stronger model within the same budget).
    rows.sort(key=lambda r: (bool(r["warnings"]), -(r["size_gb"] or 0)))
    return rows


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--profile", help="hardware_profile.json from AutoProfiler probe")
    ap.add_argument("--ram-gb", type=float)
    ap.add_argument("--vram-gb", type=float)
    ap.add_argument("--gpu-name")
    ap.add_argument("--task", default="coding",
                    help="coding / chat / translation / ... (default: coding)")
    ap.add_argument("--limit", type=int, default=5)
    ap.add_argument("--write-lock", metavar="PATH", nargs="?",
                    const="models.lock.json",
                    help="write the chosen rotation registry to PATH")
    ap.add_argument("--json", action="store_true", help="machine-readable output")
    args = ap.parse_args(argv)

    hw = {"ram_gb": args.ram_gb, "vram_gb": args.vram_gb, "gpu_name": args.gpu_name}
    if args.profile:
        hw.update({k: v for k, v in load_profile(args.profile).items() if v})
    if not hw["ram_gb"] and not hw["vram_gb"]:
        ap.error("give --profile or --ram-gb/--vram-gb: the filter needs real hardware")

    preset = hardware_preset(hw["ram_gb"], hw["vram_gb"], hw["gpu_name"])
    try:
        payload = fetch_candidates(args.task, preset, hw["ram_gb"], args.limit)
    except Exception as exc:  # catalog down != contour down; say so plainly
        print(f"Hugging Bay API unreachable ({exc}). "
              "Keep the current night model; rotation is optional.", file=sys.stderr)
        return 2

    rows = candidate_rows(payload, hw["ram_gb"], hw["vram_gb"])
    result = {
        "task": args.task,
        "hardware": {**hw, "preset": preset},
        "catalog_snapshot_at": payload.get("snapshotAt"),
        "license_notice": payload.get("licenseNotice"),
        "candidates": rows,
    }
    if args.json:
        print(json.dumps(result, indent=2, ensure_ascii=False))
    else:
        print(f"Task: {args.task} | RAM {hw['ram_gb']} GB, VRAM {hw['vram_gb']} GB "
              f"-> preset {preset} | catalog snapshot {payload.get('snapshotAt')}")
        for i, r in enumerate(rows, 1):
            mark = "OK " if not r["warnings"] else "!! "
            print(f"{mark}{i}. {r['repo']} [{r['license']}] "
                  f"{r['file']} — {r['size_gb']} GB")
            for w in r["warnings"]:
                print(f"     warning: {w}")
        print("Nothing was downloaded. Check the license upstream, download "
              "only with your consent, verify SHA-256 before first run.")
    if args.write_lock:
        lock = {
            "schema": "llm-plus/models.lock/v1",
            "task": args.task,
            "hardware_preset": preset,
            "catalog": "https://huggingbay.xyz",
            "catalog_snapshot_at": payload.get("snapshotAt"),
            "chosen": next((r for r in rows if not r["warnings"]), None),
            "fallbacks": [r for r in rows if not r["warnings"]][1:],
            "note": "Rotation registry: replace deliberately when a model "
                    "closes, turns paid, or stops fitting; verify sha256 "
                    "after every download.",
        }
        with open(args.write_lock, "w", encoding="utf-8") as fh:
            json.dump(lock, fh, indent=2, ensure_ascii=False)
        print(f"Wrote {args.write_lock}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
