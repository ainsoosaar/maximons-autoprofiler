#!/usr/bin/env python3
"""dashboard.py — static HTML dashboard for a Maximons network.

Reads nodes/, tasks/, results/ from the shared cluster folder and
writes one self-contained dashboard.html (no external assets).
Open it in any browser; regenerate to refresh. Stdlib only.

Usage: dashboard.py --dir cluster [--out cluster/dashboard.html]
"""
import argparse, html, json
from datetime import datetime, timezone
from pathlib import Path

def load_all(folder):
    out = []
    for p in sorted(Path(folder).glob("*.json")):
        try: out.append(json.loads(p.read_text(encoding="utf-8")))
        except Exception: pass
    return out

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default="cluster")
    ap.add_argument("--out", default="")
    a = ap.parse_args()
    base = Path(a.dir)
    nodes = load_all(base / "nodes")
    tasks = load_all(base / "tasks")
    results = {r["task_id"]: r for r in load_all(base / "results")}
    counts = {}
    for t in tasks:
        k = t.get("verdict") or t.get("status", "?")
        counts[k] = counts.get(k, 0) + 1
    esc = html.escape
    node_rows = "".join(
        f"<tr><td>{esc(str(n.get('node_id')))}</td><td>{n.get('ram_gb','?')} GB</td>"
        f"<td>{n.get('vram_gb','?')} GB</td><td>{n.get('bench_tok_s','—')}</td>"
        f"<td>{esc(', '.join(n.get('roles', [])))}</td>"
        f"<td>{n.get('reputation',{}).get('accepted',0)}/{n.get('reputation',{}).get('total',0)}</td>"
        f"<td>{n.get('credits',0)}</td><td>{esc(str(n.get('seen_at','')))}</td></tr>"
        for n in nodes) or "<tr><td colspan=8>no nodes yet</td></tr>"
    task_rows = "".join(
        f"<tr><td>{esc(str(t.get('task_id')))}</td><td>{esc(str(t.get('status')))}</td>"
        f"<td>{esc(str(t.get('verdict') or '—'))}</td>"
        f"<td>{esc(str(t.get('claimed_by') or t.get('assigned_to') or '—'))}</td>"
        f"<td>{t.get('min_ram_gb','?')} GB</td><td>{t.get('credits',1)}</td>"
        f"<td>{esc(str(t.get('verdict_reason') or ''))[:80]}</td></tr>"
        for t in tasks) or "<tr><td colspan=7>no tasks yet</td></tr>"
    modes = {r.get("sig_version") for r in results.values()}
    trust = "Ed25519" if modes == {2} else ("HMAC shared secret" if modes == {1} else "mixed/none")
    stats = " · ".join(f"{k}: {v}" for k, v in sorted(counts.items())) or "empty"
    page = f"""<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
<title>Maximons network</title><style>
body{{background:#0b0e14;color:#e6e6e6;font-family:system-ui,sans-serif;margin:2rem}}
h1{{color:#f5b544}}table{{border-collapse:collapse;width:100%;margin:1rem 0}}
th,td{{border:1px solid #2a3040;padding:.4rem .6rem;text-align:left;font-size:.9rem}}
th{{background:#151a26}}.muted{{color:#8a93a6}}</style></head><body>
<h1>🌐 Maximons network</h1>
<p class="muted">Generated {datetime.now(timezone.utc).strftime('%Y-%m-%d %H:%M UTC')} · tasks — {esc(stats)} · trust mode: {esc(trust)}</p>
<h2>Nodes ({len(nodes)})</h2>
<table><tr><th>Node</th><th>RAM</th><th>VRAM</th><th>tok/s</th><th>Roles</th>
<th>Reputation</th><th>Credits</th><th>Last seen</th></tr>{node_rows}</table>
<h2>Tasks ({len(tasks)})</h2>
<table><tr><th>Atom</th><th>Status</th><th>Verdict</th><th>Node</th>
<th>Min RAM</th><th>Credits</th><th>Reason</th></tr>{task_rows}</table>
</body></html>"""
    out = Path(a.out or base / "dashboard.html")
    out.write_text(page, encoding="utf-8")
    print(f"dashboard -> {out} ({len(nodes)} nodes, {len(tasks)} tasks)")

if __name__ == "__main__":
    main()
