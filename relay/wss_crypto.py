"""Opaque Nova Relay v2 envelopes. Relay never has the encryption key."""
import base64, hashlib, json, re, secrets, time, uuid
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

MAX_MESSAGE = 16_000_000
ID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

def valid_id(value):
    return isinstance(value, str) and ID.fullmatch(value) is not None

def digest(token):
    return hashlib.sha256(token.encode("utf-8")).hexdigest()

def key(secret_hash):
    return hashlib.sha256(b"nova-relay-v2\x00" + bytes.fromhex(secret_hash)).digest()

def aad(packet, direction):
    return ("nova-relay-v2|" + "|".join(packet[k] for k in ("host", "credential", "id", "kind")) + "|" + direction).encode()

def packet_valid(packet):
    return isinstance(packet, dict) and all(valid_id(packet.get(k)) for k in ("host", "credential", "id")) and packet.get("kind") in ("pair", "device") and isinstance(packet.get("box"), str) and len(packet["box"]) <= MAX_MESSAGE

def seal(packet, secret_hash, direction, value):
    nonce = secrets.token_bytes(12)
    raw = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()
    return base64.b64encode(nonce + AESGCM(key(secret_hash)).encrypt(nonce, raw, aad(packet, direction))).decode("ascii")

def unseal(packet, secret_hash, direction):
    data = base64.b64decode(packet["box"], validate=True)
    if len(data) < 28: raise ValueError("Invalid envelope")
    return json.loads(AESGCM(key(secret_hash)).decrypt(data[:12], data[12:], aad(packet, direction)))

def request(host, credential, kind, token, path, body=None):
    packet = dict(host=host, credential=credential, id=str(uuid.uuid4()), kind=kind)
    packet["box"] = seal(packet, digest(token), "request", dict(token=token, path=path, method="POST" if body is not None else "GET", body=body, time=time.time()))
    return packet
