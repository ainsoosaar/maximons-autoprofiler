"""signing.py — HMAC signatures for Maximons atoms and results.

Shared-secret model for v1+: every trusted node holds the same
network secret in its local environment (MAXIMONS_SECRET), never in
the shared folder. Coordinator signs atoms; workers verify before
solving and sign results; coordinator verifies before accepting.
A node without the secret can neither inject tasks nor forge results.

Canonical form: JSON with sorted keys, signature field excluded.
Stdlib only.
"""
import hashlib, hmac, json, os

def secret():
    return os.environ.get("MAXIMONS_SECRET", "")

def canonical(obj):
    clean = {k: v for k, v in obj.items() if k != "signature"}
    return json.dumps(clean, sort_keys=True, ensure_ascii=False).encode()

def sign(obj, key=None):
    key = key if key is not None else secret()
    if not key:
        return obj
    obj = dict(obj); obj["sig_version"] = 1
    obj["signature"] = hmac.new(key.encode(), canonical(obj),
                                hashlib.sha256).hexdigest()
    return obj

def verify(obj, key=None):
    """True if signature valid. If no secret configured locally,
    returns None (signing disabled) so callers can decide policy."""
    key = key if key is not None else secret()
    if not key:
        return None
    sig = obj.get("signature", "")
    expected = hmac.new(key.encode(), canonical(obj),
                        hashlib.sha256).hexdigest()
    return hmac.compare_digest(sig, expected)
