#!/usr/bin/env python3
"""Benchmark the node: fixed prompt against smart-auto, report tok/s.

Community practice from local-LLM groups: publish hardware + tok/s,
measured the same way, so numbers are comparable. Stdlib only.
"""
import argparse, json, time, urllib.request

PROMPT = "Count from 1 to 60, one number per line, no other text."

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--base-url", default="http://127.0.0.1:4000/v1")
    ap.add_argument("--model", default="smart-auto")
    ap.add_argument("--api-key", default="")
    ap.add_argument("--max-tokens", type=int, default=256)
    a = ap.parse_args()
    body = json.dumps({"model": a.model, "max_tokens": a.max_tokens,
                       "messages": [{"role": "user", "content": PROMPT}]}).encode()
    req = urllib.request.Request(a.base_url.rstrip("/") + "/chat/completions", data=body,
        headers={"Content-Type": "application/json",
                 **({"Authorization": f"Bearer {a.api_key}"} if a.api_key else {})})
    t0 = time.time()
    with urllib.request.urlopen(req, timeout=600) as r:
        data = json.load(r)
    dt = time.time() - t0
    usage = data.get("usage") or {}
    out = usage.get("completion_tokens") or len(
        data["choices"][0]["message"]["content"].split())
    print(json.dumps({"model": a.model, "seconds": round(dt, 2),
                      "output_tokens": out, "tok_s": round(out / dt, 1)}, indent=2))

if __name__ == "__main__":
    main()
