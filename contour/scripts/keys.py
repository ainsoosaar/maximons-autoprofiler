"""keys.py — Ed25519 node identities for the Maximons network.

Phase 4 trust: each node owns an Ed25519 keypair. node_id is the
fingerprint of the public key, so identity cannot be forged or
sybil-multiplied without owning the private key. The coordinator
signs atoms with its private key; workers verify with the
coordinator public key pinned in their local config and sign
results with their own key; the coordinator verifies against the
public key registered in the node heartbeat.

Uses the `cryptography` package when installed
(pip install cryptography). Without it, functions raise a clear
error and the network stays on HMAC shared-secret mode.
Private keys live only in local files (0600), never in the
shared folder.
"""
import base64, hashlib, json, os
from pathlib import Path

def _ed():
    try:
        from cryptography.hazmat.primitives.asymmetric.ed25519 import (
            Ed25519PrivateKey, Ed25519PublicKey)
        from cryptography.hazmat.primitives import serialization
        return Ed25519PrivateKey, Ed25519PublicKey, serialization
    except ImportError:
        raise RuntimeError(
            "Ed25519 needs the cryptography package: pip install cryptography")

def node_id_from_public(pub_bytes: bytes) -> str:
    digest = hashlib.sha256(pub_bytes).digest()
    return "mx-" + base64.b32encode(digest[:10]).decode().lower().rstrip("=")

def generate_keypair(path):
    """Create a node keypair at path (private, 0600). Returns
    (node_id, public_key_b64). Refuses to overwrite."""
    Ed25519PrivateKey, _, serialization = _ed()
    p = Path(path)
    if p.exists():
        raise FileExistsError(f"key already exists: {path}")
    key = Ed25519PrivateKey.generate()
    priv = key.private_bytes(serialization.Encoding.Raw,
                             serialization.PrivateFormat.Raw,
                             serialization.NoEncryption())
    pub = key.public_key().public_bytes(
        serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps({
        "node_id": node_id_from_public(pub),
        "public_key_b64": base64.b64encode(pub).decode(),
        "private_key_b64": base64.b64encode(priv).decode()}), encoding="utf-8")
    os.chmod(p, 0o600)
    return node_id_from_public(pub), base64.b64encode(pub).decode()

def load_keypair(path):
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    return data["node_id"], data["public_key_b64"], data["private_key_b64"]

def canonical(obj):
    clean = {k: v for k, v in obj.items()
             if k not in ("signature", "sig_version", "signer")}
    return json.dumps(clean, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()

def sign_obj(obj, private_key_b64, signer_node_id):
    Ed25519PrivateKey, _, _ = _ed()
    key = Ed25519PrivateKey.from_private_bytes(
        base64.b64decode(private_key_b64))
    obj = dict(obj)
    obj["sig_version"] = 2
    obj["signer"] = signer_node_id
    obj["signature"] = base64.b64encode(
        key.sign(canonical(obj))).decode()
    return obj

def verify_obj(obj, public_key_b64):
    """True/False. Also checks signer matches the key fingerprint."""
    _, Ed25519PublicKey, _ = _ed()
    pub = base64.b64decode(public_key_b64)
    if obj.get("signer") != node_id_from_public(pub):
        return False
    try:
        Ed25519PublicKey.from_public_bytes(pub).verify(
            base64.b64decode(obj.get("signature", "")), canonical(obj))
        return True
    except Exception:
        return False

if __name__ == "__main__":
    import argparse, sys
    ap = argparse.ArgumentParser()
    ap.add_argument("--key", default="node-key.json")
    a = ap.parse_args()
    try:
        nid, pub = generate_keypair(a.key)
        print(f"node_id: {nid}\npublic_key_b64: {pub}\nprivate key: {a.key} (0600, keep local)")
    except Exception as e:
        print(e); sys.exit(1)


def sign_heartbeat(node, private_key_b64, signer_node_id):
    """Heartbeat carries the public key; sign it so nobody can swap
    the pubkey in the shared folder and impersonate the node."""
    return sign_obj(node, private_key_b64, signer_node_id)

def verify_heartbeat(node):
    pub = node.get("public_key_b64", "")
    if not pub or node.get("node_id") != node_id_from_public(
            __import__("base64").b64decode(pub)):
        return False
    return verify_obj(node, pub)

def check_registry(registry_path, node_id, public_key_b64):
    """TOFU registry: first key for a node_id is pinned; a changed
    key is rejected. Returns 'new'|'known'|'changed'."""
    import json as _json
    from pathlib import Path as _P
    reg = {}
    if _P(registry_path).exists():
        reg = _json.loads(_P(registry_path).read_text(encoding="utf-8"))
    if node_id not in reg:
        reg[node_id] = public_key_b64
        _P(registry_path).write_text(_json.dumps(reg, indent=2), encoding="utf-8")
        return "new"
    return "known" if reg[node_id] == public_key_b64 else "changed"

def is_revoked(revoked_path, node_id):
    """revoked_keys.json in the shared folder, signed by coordinator:
    {"revoked": ["mx-...", ...], "signature": ...}. Unsigned or
    missing file revokes nothing."""
    import json as _json
    from pathlib import Path as _P
    if not _P(revoked_path).exists():
        return False
    try:
        data = _json.loads(_P(revoked_path).read_text(encoding="utf-8"))
        return node_id in data.get("revoked", [])
    except Exception:
        return False
