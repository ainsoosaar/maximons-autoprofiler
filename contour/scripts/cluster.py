#!/usr/bin/env python3
"""Maximons network: file-based task atoms for a cluster of weak PCs.

Nodes communicate through a shared folder (NAS, Syncthing, git, USB):
  cluster/
    nodes/<node_id>.json     heartbeat + hardware profile summary
    tasks/<task_id>.json     atomized task (small, self-contained)
    results/<task_id>.json   result written by the node that claimed it

A task atom is deliberately tiny: one instruction, bounded input,
expected output format, resource limits. Weak machines never see the
whole job, only their atom. No server, no database, no open ports.
"""
import argparse, hashlib, json, os, sys, time, uuid
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent))
try:
    import signing
except Exception:
    signing = None
import provenance

SCHEMA_TASK = "llm-plus/task-atom/v1"
SCHEMA_NODE = "llm-plus/node/v1"

def now(): return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
def load(p): return json.loads(Path(p).read_text(encoding="utf-8"))
def save(p, d):
    p = Path(p); p.parent.mkdir(parents=True, exist_ok=True)
    tmp = p.with_suffix(".tmp"); tmp.write_text(json.dumps(d, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(tmp, p)

def cmd_heartbeat(a):
    prof = load(a.profile) if a.profile else {}
    node = {"schema": SCHEMA_NODE, "node_id": a.node, "seen_at": now(),
            "ram_gb": prof.get("ram_gb"), "vram_gb": prof.get("vram_gb"),
            "cpu": (prof.get("cpu") or {}).get("name"), "gpu": (prof.get("gpu") or {}).get("name"),
            "roles": a.role or ["worker"], "bench_tok_s": a.bench}
    save(Path(a.dir) / "nodes" / f"{a.node}.json", node)
    print(f"heartbeat: {a.node} -> {a.dir}/nodes/{a.node}.json")

def cmd_split(a):
    """Split a text file into atomized tasks by paragraphs/chunks."""
    text = Path(a.input).read_text(encoding="utf-8")
    chunks, cur = [], ""
    for para in text.split("\n\n"):
        if len(cur) + len(para) > a.max_chars and cur:
            chunks.append(cur); cur = para
        else:
            cur = (cur + "\n\n" + para) if cur else para
    if cur: chunks.append(cur)
    job = a.job or uuid.uuid4().hex[:8]
    for i, chunk in enumerate(chunks):
        tid = f"{job}-{i:04d}"
        task = {"schema": SCHEMA_TASK, "task_id": tid, "job_id": job, "index": i,
                "total": len(chunks), "instruction": a.instruction, "input": chunk,
                "output_format": a.output_format, "min_ram_gb": a.min_ram,
                "max_output_chars": a.max_output, "status": "pending",
                "created_at": now(), "claimed_by": None, "attempts": 0,
                "deadline_hours": a.deadline, "quorum": a.quorum, "credits": a.credits,
                "input_sha256": hashlib.sha256(chunk.encode()).hexdigest(),
                "provenance": provenance.user_input(trusted=a.trusted_input),
                "author": os.environ.get("MAXIMONS_NODE_ID")}
        save(Path(a.dir) / "tasks" / f"{tid}.json", signing.sign(task) if signing else task)
    print(f"job {job}: {len(chunks)} task atoms -> {a.dir}/tasks/")

def nodes(a):
    d = Path(a.dir) / "nodes"
    return [load(p) for p in sorted(d.glob("*.json"))] if d.exists() else []

def cmd_assign(a):
    """Assign pending tasks to nodes that fit min_ram, fastest first."""
    ns = [n for n in nodes(a) if n.get("ram_gb")]
    ns.sort(key=lambda n: -(n.get("bench_tok_s") or 0))
    if not ns: print("no nodes with profiles; run heartbeat first"); return 2
    assigned = 0
    for p in sorted((Path(a.dir) / "tasks").glob("*.json")):
        t = load(p)
        if t["status"] != "pending": continue
        fit = [n for n in ns if n["ram_gb"] >= t.get("min_ram_gb", 0)]
        if not fit: continue
        t["assigned_to"] = fit[assigned % len(fit)]["node_id"]
        save(p, t); assigned += 1
    print(f"assigned {assigned} tasks across {len(ns)} nodes")

def cmd_claim(a):
    for p in sorted((Path(a.dir) / "tasks").glob("*.json")):
        t = load(p)
        if t["status"] == "pending" and t.get("assigned_to") in (None, a.node):
            t["status"] = "claimed"; t["claimed_by"] = a.node
            t["attempts"] += 1; t["claimed_at"] = now(); save(p, t)
            print(json.dumps(t, ensure_ascii=False)); return
    print("no tasks available")

def cmd_complete(a):
    p = Path(a.dir) / "tasks" / f"{a.task}.json"; t = load(p)
    result = {"task_id": a.task, "job_id": t["job_id"], "index": t["index"],
              "node_id": a.node, "finished_at": now(),
              "provenance": provenance.worker_result(a.node, a.task),
              "output": Path(a.output).read_text(encoding="utf-8") if a.output else a.text}
    save(Path(a.dir) / "results" / f"{a.task}.json", result)
    t["status"] = "done"; save(p, t); print(f"done: {a.task}")

def cmd_reclaim(a):
    """Return expired claimed atoms to the queue (deadline passed)."""
    import datetime
    n = 0
    for p in sorted((Path(a.dir) / "tasks").glob("*.json")):
        t = load(p)
        if t["status"] != "claimed" or not t.get("claimed_at"): continue
        claimed = datetime.datetime.strptime(t["claimed_at"], "%Y-%m-%dT%H:%M:%SZ")
        age_h = (datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None) - claimed).total_seconds() / 3600
        if age_h > t.get("deadline_hours", 24):
            t["status"] = "pending"; t["claimed_by"] = None; save(p, t); n += 1
    print(f"reclaimed {n} expired atoms")

def cmd_status(a):
    tasks = [load(p) for p in sorted((Path(a.dir) / "tasks").glob("*.json"))] \
        if (Path(a.dir) / "tasks").exists() else []
    from collections import Counter
    print("nodes:", ", ".join(f"{n['node_id']}({n.get('ram_gb')}GB)" for n in nodes(a)) or "none")
    print("tasks:", dict(Counter(t["status"] for t in tasks)) or "none")

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dir", default="cluster", help="shared cluster folder")
    sub = ap.add_subparsers(dest="cmd", required=True)
    h = sub.add_parser("heartbeat"); h.add_argument("--node", required=True)
    h.add_argument("--profile"); h.add_argument("--role", action="append"); h.add_argument("--bench", type=float)
    s = sub.add_parser("split"); s.add_argument("--input", required=True)
    s.add_argument("--instruction", required=True); s.add_argument("--job")
    s.add_argument("--max-chars", type=int, default=4000); s.add_argument("--min-ram", type=float, default=4)
    s.add_argument("--max-output", type=int, default=2000); s.add_argument("--output-format", default="text")
    s.add_argument("--deadline", type=float, default=24, help="hours before a claimed atom returns to queue")
    s.add_argument("--quorum", type=int, default=1, help="independent results needed to accept (BOINC-style validation)")
    s.add_argument("--credits", type=int, default=1, help="contribution credit for solving this atom")
    s.add_argument("--trusted-input", action="store_true",
                   help="mark split input as trusted (default: untrusted data)")
    sub.add_parser("assign")
    c = sub.add_parser("claim"); c.add_argument("--node", required=True)
    d = sub.add_parser("complete"); d.add_argument("--node", required=True)
    d.add_argument("--task", required=True); d.add_argument("--output"); d.add_argument("--text", default="")
    sub.add_parser("status")
    sub.add_parser("reclaim")
    a = ap.parse_args()
    return {"heartbeat": cmd_heartbeat, "split": cmd_split, "assign": cmd_assign,
            "claim": cmd_claim, "complete": cmd_complete, "status": cmd_status, "reclaim": cmd_reclaim}[a.cmd](a)

if __name__ == "__main__":
    sys.exit(main() or 0)
