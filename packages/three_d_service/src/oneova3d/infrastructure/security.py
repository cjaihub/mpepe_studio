"""Security adapters: ClamAV scanning, Cloud CDN URL signing, audit logging."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import logging
import struct
import time
from typing import Any
from urllib.parse import quote

from ..domain.errors import ProviderError
from ..ports import AuditLog, CdnSigner, MalwareScanner, ScanResult

log = logging.getLogger("oneova3d.audit")


class ClamdScanner(MalwareScanner):
    """Talks to a clamd sidecar over TCP using the INSTREAM protocol."""

    CHUNK = 64 * 1024

    def __init__(self, host: str, port: int, timeout_s: float = 60):
        self.host, self.port, self.timeout_s = host, port, timeout_s

    async def scan(self, data: bytes) -> ScanResult:
        try:
            reader, writer = await asyncio.wait_for(asyncio.open_connection(self.host, self.port), 5)
        except (OSError, TimeoutError) as e:
            # Fail closed: an unavailable scanner must never let files through.
            raise ProviderError(f"Malware scanner unavailable: {e}", retryable=True) from e
        try:
            writer.write(b"zINSTREAM\0")
            for i in range(0, len(data), self.CHUNK):
                chunk = data[i : i + self.CHUNK]
                writer.write(struct.pack(">I", len(chunk)) + chunk)
            writer.write(struct.pack(">I", 0))
            await writer.drain()
            reply = (await asyncio.wait_for(reader.read(4096), self.timeout_s)).decode(errors="replace")
        finally:
            writer.close()
        reply = reply.strip("\0\n ")
        if reply.endswith("OK"):
            return ScanResult(clean=True)
        if "FOUND" in reply:
            sig = reply.split(":", 1)[-1].replace("FOUND", "").strip()
            return ScanResult(clean=False, signature=sig)
        raise ProviderError(f"Unexpected clamd reply: {reply[:120]}", retryable=True)


class NoopScanner(MalwareScanner):
    """Development only — config validation forbids it in staging/production."""

    async def scan(self, data: bytes) -> ScanResult:
        # EICAR test string still trips it so tests can exercise the reject path.
        return ScanResult(clean=b"EICAR-STANDARD-ANTIVIRUS-TEST-FILE" not in data, signature="Eicar-Test")


class CloudCdnSigner(CdnSigner):
    """Cloud CDN signed URLs (HMAC-SHA1 over URL+Expires+KeyName)."""

    def __init__(self, base_url: str, key_name: str, key_b64: str):
        self.base_url = base_url.rstrip("/")
        self.key_name = key_name
        self.key = base64.urlsafe_b64decode(key_b64 + "=" * (-len(key_b64) % 4))

    def sign(self, key: str, ttl_s: int) -> str:
        expires = int(time.time()) + ttl_s
        url = f"{self.base_url}/{quote(key)}"
        to_sign = f"{url}?Expires={expires}&KeyName={self.key_name}"
        sig = base64.urlsafe_b64encode(hmac.new(self.key, to_sign.encode(), hashlib.sha1).digest()).decode()
        return f"{to_sign}&Signature={sig}"


class FirestoreAuditLog(AuditLog):
    """Append-only audit trail in Firestore + structured log line for Cloud Logging sinks."""

    def __init__(self, db: Any, collection: str):
        self.db, self.collection = db, collection

    async def record(self, actor, action, resource, outcome="ok", details=None) -> None:
        from google.cloud import firestore

        entry = {"actor": actor, "action": action, "resource": resource, "outcome": outcome,
                 "details": details or {}, "at": firestore.SERVER_TIMESTAMP}
        log.info("audit", extra={"audit": {k: v for k, v in entry.items() if k != "at"}})
        try:
            await self.db.collection(self.collection).add(entry)
        except Exception:  # noqa: BLE001 — audit write failure must not break the request; log line remains
            log.exception("audit write failed", extra={"action": action, "resource": resource})


def hash_ip(ip: str | None, salt: str) -> str | None:
    """Store a salted hash, never the raw IP (privacy)."""
    if not ip:
        return None
    return hashlib.sha256(f"{salt}:{ip}".encode()).hexdigest()[:24]
