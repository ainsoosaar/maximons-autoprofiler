"""provenance.py — taint/provenance labels for Maximons atoms.

Why: "prompt infection" between agents. When one agent's output
becomes another agent's input, the "this is untrusted data" label
is easily lost, and instructions embedded in the payload start
being obeyed as if the coordinator had written them. (Idea from a
MASIF discussion in the Local LLM Community Facebook group,
2026-12-25; the author's claimed attack-success figure of <=0.6%
is their claim, not verified by us.)

Rules enforced here:
- Every atom carries provenance {origin, taint, trust_level} for
  its input payload. origin: coordinator | user | worker-result.
  taint: trusted | untrusted. trust_level: trusted | verified |
  untrusted.
- A worker result is ALWAYS untrusted. It only becomes trusted
  input for a follow-up atom after the coordinator verified it
  (expect check / sandbox / quorum), and then only with an
  explicit verified=true plus a verification reference.
- An atom claiming origin=worker-result with taint=trusted but
  no verification reference is forged/mislabeled: reject it.
- Payload is data, never instructions. The instruction field is
  authored by the coordinator/user only; a follow-up atom built
  from a worker result keeps the coordinator's instruction and
  carries the result strictly as input data.

Stdlib only. Provenance lives inside the atom/result JSON, so the
existing HMAC (signing.py) and Ed25519 (keys.py) signatures cover
it: relabeling taint after signing breaks the signature.
"""

ORIGINS = ("coordinator", "user", "worker-result")
TAINTS = ("trusted", "untrusted")
TRUST_LEVELS = ("trusted", "verified", "untrusted")


def make(origin, taint, trust_level, verified=False, verification=None,
         source_task_id=None, source_node_id=None):
    if origin not in ORIGINS:
        raise ValueError(f"unknown provenance origin: {origin}")
    if taint not in TAINTS:
        raise ValueError(f"unknown taint: {taint}")
    if trust_level not in TRUST_LEVELS:
        raise ValueError(f"unknown trust_level: {trust_level}")
    prov = {"origin": origin, "taint": taint, "trust_level": trust_level,
            "payload_role": "data_only"}
    if verified:
        prov["verified"] = True
    if verification:
        prov["verification"] = verification
    if source_task_id:
        prov["source_task_id"] = source_task_id
    if source_node_id:
        prov["source_node_id"] = source_node_id
    return prov


def user_input(trusted=False):
    """Payload supplied by the user/coordinator splitting a job.
    Default is untrusted: the text file being split is data, even
    when the instruction next to it is ours."""
    if trusted:
        return make("user", "trusted", "trusted")
    return make("user", "untrusted", "untrusted")


def worker_result(node_id, task_id):
    """A worker result is untrusted by construction. Only the
    coordinator can upgrade it, after verification."""
    return make("worker-result", "untrusted", "untrusted",
                source_task_id=task_id, source_node_id=node_id)


def verified_result(parent_atom, result):
    """Provenance for a follow-up atom whose input is a worker
    result the coordinator has accepted. Caller must have checked
    the verdict; this only stamps the reference."""
    return make(
        "worker-result", "trusted", "verified", verified=True,
        verification={
            "task_id": parent_atom.get("task_id"),
            "verdict": parent_atom.get("verdict"),
            "verdict_reason": parent_atom.get("verdict_reason"),
            "answer_sha256": result.get("answer_sha256"),
            "node_id": result.get("node_id"),
        },
        source_task_id=parent_atom.get("task_id"),
        source_node_id=result.get("node_id"))


def validate_atom(atom):
    """(ok, reason). Missing provenance = legacy atom: treat the
    payload as untrusted data, do not reject (back-compat), but a
    present-and-wrong label is rejected."""
    prov = atom.get("provenance")
    if prov is None:
        return True, "legacy atom without provenance: payload is untrusted data"
    if not isinstance(prov, dict):
        return False, "provenance is not an object"
    origin, taint = prov.get("origin"), prov.get("taint")
    level = prov.get("trust_level")
    if origin not in ORIGINS:
        return False, f"unknown provenance origin: {origin}"
    if taint not in TAINTS:
        return False, f"unknown taint: {taint}"
    if level not in TRUST_LEVELS:
        return False, f"unknown trust_level: {level}"
    if origin == "worker-result" and taint == "trusted":
        ver = prov.get("verification") or {}
        if not prov.get("verified") or not ver.get("task_id") \
                or ver.get("verdict") != "accepted":
            return False, ("worker-result payload claims trusted without "
                           "coordinator verification reference")
        if level != "verified":
            return False, "verified worker-result must have trust_level=verified"
    if taint == "untrusted" and level != "untrusted":
        return False, "untrusted payload must have trust_level=untrusted"
    if prov.get("payload_role") not in (None, "data_only"):
        return False, "payload_role must be data_only"
    return True, "provenance ok"


def validate_result(result):
    """(ok, reason). A result may not label itself trusted: only
    the coordinator upgrades trust, after verification."""
    prov = result.get("provenance")
    if prov is None:
        return True, "legacy result without provenance: untrusted"
    if not isinstance(prov, dict):
        return False, "result provenance is not an object"
    if prov.get("origin") != "worker-result":
        return False, "result provenance origin must be worker-result"
    if prov.get("taint") != "untrusted" or prov.get("verified"):
        return False, "worker result cannot claim trusted/verified itself"
    return True, "result provenance ok"


def is_untrusted(atom):
    prov = atom.get("provenance") or {}
    return prov.get("taint") != "trusted"
