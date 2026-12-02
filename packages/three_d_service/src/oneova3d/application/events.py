"""Inbound events: AI completion callbacks, Cloud Storage upload events, and the stuck-job sweeper."""

from __future__ import annotations

import hashlib
import hmac
import logging
import re
import time
from datetime import datetime
from typing import Any, Literal

from pydantic import BaseModel, Field

from ..domain.errors import Conflict, Unauthenticated
from ..domain.models import STAGE_POOL, JobStatus, Stage
from ..infrastructure.media import IMAGE_TYPES, VIDEO_TYPES, sniff
from ..ports import TaskMessage
from .deps import Deps

log = logging.getLogger(__name__)

SIGNATURE_TOLERANCE_S = 300
SHOP_MEDIA = re.compile(r"^shops/[A-Za-z0-9_-]+/products/[A-Za-z0-9_-]+/[^/]+$")


class AiCallback(BaseModel):
    job_id: str = Field(pattern=r"^job_[a-f0-9]{24}$")
    stage: Stage
    capability: str = Field(max_length=64)
    task_id: str = Field(max_length=200)
    status: Literal["succeeded", "failed"]
    outputs: dict[str, str | list[str]] = Field(default_factory=dict)
    gpu_seconds: float = Field(default=0, ge=0, le=86_400)
    metrics: dict[str, Any] = Field(default_factory=dict)
    result: dict[str, Any] = Field(default_factory=dict)  # inline JSON (scan_mesh ratio, project_points hits)
    error: str | None = Field(default=None, max_length=1000)


def sign(secret: str, timestamp: str, body: bytes) -> str:
    """Signature scheme shared with the model server: sha256=HMAC(secret, "<ts>.<raw body>")."""
    mac = hmac.new(secret.encode(), timestamp.encode() + b"." + body, hashlib.sha256).hexdigest()
    return f"sha256={mac}"


def verify_signature(secret: str, timestamp: str | None, signature: str | None, body: bytes) -> None:
    if not timestamp or not signature:
        raise Unauthenticated("Missing signature")
    try:
        ts = int(timestamp)
    except ValueError as e:
        raise Unauthenticated("Bad timestamp") from e
    if abs(time.time() - ts) > SIGNATURE_TOLERANCE_S:
        raise Unauthenticated("Stale signature")
    if not hmac.compare_digest(sign(secret, timestamp, body), signature):
        raise Unauthenticated("Bad signature")


class EventService:
    def __init__(self, deps: Deps):
        self.deps = deps

    # ── AI completion callbacks ─────────────────────────────────────────
    async def ai_completed(self, cb: AiCallback) -> str:
        """Record an async provider result and re-queue the waiting stage. Idempotent."""
        d = self.deps
        for _ in range(5):
            job = await d.jobs.get(cb.job_id)
            if job is None or job.status.terminal:
                return "ignored"
            entry = job.artifacts.get("callbacks", {}).get(cb.stage.value, {}).get(cb.capability)
            if not entry or entry.get("task_id") != cb.task_id or entry.get("status") != "pending":
                return "ignored"  # duplicate, stale or unknown task
            prefix = (entry.get("output_prefix") or "").rstrip("/")

            def key(rel: str, prefix: str = prefix) -> str:
                return f"{prefix}/{rel.lstrip('/')}"

            provider = d.router.get(entry["provider_id"])
            price = float(provider.spec.config.get("gpu_price_per_second", 0)) if provider else 0.0
            per_call = provider.spec.cost.per_call_usd if provider else 0.0
            since = datetime.fromisoformat(entry["since"])
            entry.update({
                "status": cb.status,
                "output_keys": {k: [key(x) for x in v] if isinstance(v, list) else key(v)
                                for k, v in cb.outputs.items()},
                "output": {**cb.metrics, **cb.result},
                "cost_usd": per_call + cb.gpu_seconds * price,
                "latency_ms": int((d.now() - since).total_seconds() * 1000),
                "error": cb.error,
            })
            try:
                await d.jobs.save(job, job.revision)
            except Conflict:
                continue
            if job.current_stage == cb.stage:
                await d.queue.publish(STAGE_POOL[cb.stage], TaskMessage(job_id=job.job_id, stage=cb.stage.value))
            return "accepted"
        raise Conflict("Job is busy; retry the callback", details={"retryable": True})

    async def sweep(self, limit: int = 200) -> dict[str, int]:
        """Re-queue jobs whose async task never called back (Cloud Scheduler, every 5 minutes)."""
        d = self.deps
        requeued = 0
        for job in await d.jobs.list(status=JobStatus.RUNNING.value, limit=limit):
            stage = job.current_stage
            if stage is None or (job.lease_until and job.lease_until > d.now()):
                continue
            pending = job.artifacts.get("callbacks", {}).get(stage.value, {})
            expired = [
                e for e in pending.values()
                if e.get("status") == "pending"
                and (d.now() - datetime.fromisoformat(e["since"])).total_seconds() > d.settings.callback_timeout_s
            ]
            if expired:
                await d.queue.publish(STAGE_POOL[stage], TaskMessage(job_id=job.job_id, stage=stage.value))
                requeued += 1
        return {"requeued": requeued}

    # ── Cloud Storage events (GCS → Pub/Sub notification → push) ─────────
    async def storage_object(self, event_type: str, attributes: dict[str, str], obj: dict[str, Any]) -> str:
        """Scan seller uploads as soon as they land: reject early, and let the pipeline skip re-scanning."""
        d, s = self.deps, self.deps.settings
        name = str(obj.get("name") or attributes.get("objectId") or "")
        if event_type != "OBJECT_FINALIZE" or not SHOP_MEDIA.match(name):
            return "ignored"
        generation = str(obj.get("generation") or attributes.get("objectGeneration") or "")
        size = int(obj.get("size") or 0)
        if size > s.max_video_bytes:
            return "ignored"  # storage.rules already cap sizes; nothing to scan early
        info = await d.storage.stat(name)
        if info is None or (generation and info.generation and info.generation != generation):
            return "ignored"  # deleted or replaced since the event
        data = await d.storage.get(name)
        if sniff(data) not in (IMAGE_TYPES | VIDEO_TYPES) - {"image/heic"}:
            return "ignored"  # e.g. a seller's own .glb: not a 3D-generation input
        result = await d.scanner.scan(data)  # ProviderError (scanner down) → 503 → Pub/Sub retries
        if not result.clean:
            await d.storage.delete(name)
            await d.audit.record("system", "malware_detected", name, "blocked", {"signature": result.signature})
            return "rejected"
        await d.scans.mark_clean(name, info.generation or generation)
        return "clean"
