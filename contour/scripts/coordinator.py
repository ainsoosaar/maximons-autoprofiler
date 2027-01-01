#!/usr/bin/env python3
"""coordinator.py — Maximons network coordinator (one machine).

Assigns pending atoms to nodes by RAM/benchmark (via cluster.py
rules), reclaims expired claims, verifies results and keeps node
reputation (accepted/total) in the node heartbeat files.

Verification types (expect field on the atom, optional):
  {"type": "contains", "value": "..."}   substring check
  {"type": "exact", "value": "..."}      exact match (trimmed)
  {"type": "json"}                       answer must parse as JSON
  {"type": "code", "language": "python", "test": "assert ..."}
      Runs answer+test with python -c ON THE COORDINATOR.
      Only enable for your own tasks: this executes model output.
      Pass --allow-code-tests to opt in; default is off.

Quorum: atoms with quorum>1 need that many results with identical
answer_sha256 before acceptance (BOINC-style validation).
Stdlib only. Usage: coordinator.py --dir cluster [--once]
"""
import argparse, hashlib, json, os, subprocess, sys, time, uuid
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
try:
    import signing
except Exception:
    signing = None
import provenance

def load(p): return json.loads(Path(p).read_text(encoding="utf-8"))
def save(p, obj):
    tmp = Path(str(p) + ".tmp")
    tmp.write_text(json.dumps(obj, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(p)

def run_code_sandboxed(code):
    """Run model code in a throwaway Docker container when Docker is
    available: no network, read-only fs, memory/cpu/time limits,
    non-root. Falls back to a plain subprocess ONLY when Docker is
    absent, and says so in the verdict reason."""
    import shutil
    if shutil.which("docker"):
        try:
            r = subprocess.run(
                ["docker", "run", "--rm", "--network", "none",
                 "--read-only", "--memory", "256m", "--cpus", "0.5",
                 "--pids-limit", "64", "--tmpfs", "/tmp:size=16m",
                 "--user", "65534:65534", "-i", "python:3.12-slim",
                 "python3", "-c", code],
                capture_output=True, text=True, timeout=60)
            out = (r.stdout + r.stderr)[:65536]
            return r.returncode == 0, ("sandbox ok" if r.returncode == 0 else out[:200])
        except Exception as e:
            return False, f"sandbox error: {str(e)[:150]}"
    try:
        r = subprocess.run([sys.executable, "-c", code],
                           capture_output=True, text=True, timeout=60)
        return r.returncode == 0, "NO SANDBOX (docker absent): " + (r.stderr or "ok")[:150]
    except Exception as e:
        return False, str(e)[:200]

def make_followup(base, parent_task_id, instruction, allow_untrusted=False,
                  min_ram=4, max_output=2000, output_format="text",
                  deadline=24, quorum=1, credits=1, expect=None):
    """Build a follow-up atom whose input is a worker result.

    The instruction is always the coordinator's own text; the
    result answer becomes input DATA only. If the parent result
    was not accepted by verification, refuse — unless the
    coordinator explicitly passes allow_untrusted, in which case
    the atom is forced taint=untrusted and the worker treats the
    payload strictly as data (schema boundary in node_worker).
    Returns (atom, path) or raises ValueError with the reason."""
    tp = Path(base) / "tasks" / f"{parent_task_id}.json"
    rp = Path(base) / "results" / f"{parent_task_id}.json"
    if not tp.exists() or not rp.exists():
        raise ValueError(f"parent task/result not found: {parent_task_id}")
    parent, result = load(tp), load(rp)
    ok, reason = provenance.validate_result(result)
    if not ok:
        raise ValueError(f"parent result provenance invalid: {reason}")
    answer = result.get("answer", result.get("output", ""))
    if parent.get("verdict") == "accepted":
        prov = provenance.verified_result(parent, result)
    elif allow_untrusted:
        prov = provenance.worker_result(result.get("node_id"), parent_task_id)
    else:
        raise ValueError(
            f"refusing follow-up from unverified result {parent_task_id} "
            f"(verdict={parent.get('verdict')!r}); verify it first or pass "
            f"--allow-untrusted-input to force taint=untrusted data-only")
    job = parent.get("job_id") or uuid.uuid4().hex[:8]
    tid = f"{job}-f{uuid.uuid4().hex[:6]}"
    atom = {"schema": "llm-plus/task-atom/v1", "task_id": tid, "job_id": job,
            "index": 0, "total": 1, "instruction": instruction,
            "input": answer, "output_format": output_format,
            "min_ram_gb": min_ram, "max_output_chars": max_output,
            "status": "pending", "created_at": time.strftime(
                "%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "claimed_by": None, "attempts": 0, "deadline_hours": deadline,
            "quorum": quorum, "credits": credits,
            "input_sha256": hashlib.sha256(answer.encode()).hexdigest(),
            "provenance": prov,
            "author": os.environ.get("MAXIMONS_NODE_ID")}
    if expect:
        atom["expect"] = expect
    out = Path(base) / "tasks" / f"{tid}.json"
    atom = signing.sign(atom) if signing else atom
    save(out, atom)
    return atom, out

def verify(atom, result, allow_code, require_sandbox=False):
    if "error" in result: return False, "worker error"
    ok, reason = provenance.validate_result(result)
    if not ok: return False, reason
    ok, reason = provenance.validate_atom(atom)
    if not ok: return False, reason
    exp = atom.get("expect")
    if not exp: return True, "no expect defined"
    ans = result.get("answer", "")
    kind = exp.get("type")
    if kind == "contains":
        return (exp.get("value", "") in ans), "contains check"
    if kind == "exact":
        return ans.strip() == exp.get("value", "").strip(), "exact check"
    if kind == "json":
        try: json.loads(ans); return True, "json parses"
        except Exception: return False, "json parse failed"
    if kind == "code":
        if not allow_code: return False, "code tests disabled (use --allow-code-tests)"
        code = ans + "\n" + exp.get("test", "")
        import shutil
        if require_sandbox and not shutil.which("docker"):
            return False, "NO SANDBOX: rejected (--require-sandbox)"
        return run_code_sandboxed(code)
    return False, f"unknown expect type {kind}"

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default="cluster")
    ap.add_argument("--poll", type=int, default=15)
    ap.add_argument("--once", action="store_true")
    ap.add_argument("--require-ed25519", action="store_true",
                    help="reject v1/HMAC results; Ed25519 only")
    ap.add_argument("--require-sandbox", action="store_true",
                    help="reject code tests when Docker sandbox is unavailable")
    ap.add_argument("--allow-code-tests", action="store_true",
                    help="execute model code for expect.type=code (own tasks only)")
    ap.add_argument("--followup-from", metavar="TASK_ID",
                    help="create a follow-up atom from this task's result and exit")
    ap.add_argument("--instruction", help="coordinator instruction for the follow-up atom")
    ap.add_argument("--allow-untrusted-input", action="store_true",
                    help="allow follow-up from an unverified result, forced taint=untrusted")
    ap.add_argument("--min-ram", type=float, default=4)
    a = ap.parse_args()
    base = Path(a.dir)
    if a.followup_from:
        if not a.instruction:
            print("--followup-from needs --instruction (coordinator's own text)")
            return 2
        try:
            atom, out = make_followup(base, a.followup_from, a.instruction,
                                      allow_untrusted=a.allow_untrusted_input,
                                      min_ram=a.min_ram)
        except ValueError as e:
            print(f"[coord] {e}"); return 2
        print(f"[coord] follow-up {atom['task_id']} -> {out} "
              f"taint={atom['provenance']['taint']} "
              f"trust_level={atom['provenance']['trust_level']}")
        return 0
    print(f"[coord] shared={base} code_tests={a.allow_code_tests} "
          f"mode={'ed25519-required' if a.require_ed25519 else 'hmac-or-ed25519'}")
    while True:
        nodes = {}
        for p in (base / "nodes").glob("*.json"):
            try: n = load(p); nodes[n["node_id"]] = (p, n)
            except Exception: pass
        accepted = rejected = pending = 0
        for tp in sorted((base / "tasks").glob("*.json")):
            try: t = load(tp)
            except Exception: continue
            rp = base / "results" / f"{t['task_id']}.json"
            if t.get("status") == "done" and rp.exists() and not t.get("verdict"):
                res = load(rp)
                if t.get("quorum", 1) > 1:
                    same = [r for r in (load(x) for x in (base / "results").glob(f"{t['task_id']}*.json"))
                            if r.get("answer_sha256") == res.get("answer_sha256")]
                    if len(same) < t["quorum"]:
                        print(f"[coord] {t['task_id']} quorum not met ({len(same)}/{t['quorum']})")
                        pending += 1; continue
                if res.get("task_id") != t["task_id"]:
                    ok, reason = False, "replay: result task_id mismatch"
                    t["verdict"] = "rejected"; t["verdict_reason"] = reason; save(tp, t); continue
                if t.get("author") and res.get("node_id") == t.get("author"):
                    ok, reason = False, "self-dealing: author cannot solve own atom"
                    t["verdict"] = "rejected"; t["verdict_reason"] = reason; save(tp, t); continue
                if a.require_ed25519 and res.get("sig_version") != 2:
                    ok, reason = False, "v1/HMAC rejected (--require-ed25519)"
                elif signing and res.get("sig_version") == 1 and signing.verify(res) is False:
                    ok, reason = False, "bad result signature"
                else:
                    ok, reason = verify(t, res, a.allow_code_tests, a.require_sandbox)
                t["verdict"] = "accepted" if ok else "rejected"
                t["verdict_reason"] = reason
                # Trust upgrade happens here and only here: an
                # accepted result may feed a follow-up atom as
                # verified input; anything else stays untrusted.
                t["result_provenance"] = (
                    provenance.verified_result(t, res) if ok else
                    provenance.worker_result(res.get("node_id"), t["task_id"]))
                save(tp, t)
                node_id = load(rp).get("node_id")
                if node_id in nodes:
                    p, n = nodes[node_id]
                    rep = n.setdefault("reputation", {"accepted": 0, "total": 0})
                    rep["total"] += 1; rep["accepted"] += int(ok)
                    n["credits"] = n.get("credits", 0) + (t.get("credits", 1) if ok else 0)
                    save(p, n)
                print(f"[coord] {t['task_id']} {t['verdict']} ({reason})")
            if t.get("verdict") == "accepted": accepted += 1
            elif t.get("verdict") == "rejected": rejected += 1
            elif t.get("status") in ("pending", "assigned", "claimed"): pending += 1
        print(f"[coord] nodes={len(nodes)} accepted={accepted} rejected={rejected} pending={pending}")
        if a.once: return 0
        time.sleep(a.poll)

if __name__ == "__main__":
    sys.exit(main())
