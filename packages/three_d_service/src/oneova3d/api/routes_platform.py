"""Product AI (/api/v1/ai/*), admin monitoring (/api/v1/admin/*) and webhooks (/api/v1/webhooks/*)."""

from __future__ import annotations

import base64
import binascii
import json
from datetime import datetime
from typing import Annotated, get_args

from fastapi import APIRouter, Header, Query, Request, Response
from pydantic import ValidationError

from .. import __version__
from ..application.access import require_admin
from ..application.ai_service import AiInput, Task
from ..application.events import AiCallback, verify_signature
from ..domain.errors import InvalidInput, NotFound
from ..domain.models import JobKind, JobStatus, WorkerPool
from .dependencies import AiCaller, C, Reader, Service

ai = APIRouter(prefix="/api/v1/ai", tags=["ai"])
admin = APIRouter(prefix="/api/v1/admin", tags=["admin"])
webhooks = APIRouter(prefix="/api/v1/webhooks", tags=["webhooks"])


# ── Product AI ───────────────────────────────────────────────────────────────


@ai.post("/analyze", summary="Analyze an uploaded product (photos + optional text)")
async def analyze(body: AiInput, p: AiCaller, c: C) -> dict:
    return await c.ai.run(p, "analyze", body)


@ai.post("/description", summary="Generate a title and description")
async def description(body: AiInput, p: AiCaller, c: C) -> dict:
    return await c.ai.run(p, "description", body)


@ai.post("/category", summary="Predict the product category")
async def category(body: AiInput, p: AiCaller, c: C) -> dict:
    return await c.ai.run(p, "category", body)


@ai.post("/tags", summary="Generate searchable tags")
async def tags(body: AiInput, p: AiCaller, c: C) -> dict:
    return await c.ai.run(p, "tags", body)


@ai.post("/translate", summary="Translate product title and description")
async def translate(body: AiInput, p: AiCaller, c: C) -> dict:
    return await c.ai.run(p, "translate", body)


@ai.post("/moderate", summary="Check a listing against marketplace policy")
async def moderate(body: AiInput, p: AiCaller, c: C) -> dict:
    return await c.ai.run(p, "moderate", body)


@ai.post("/condition", summary="Grade the item's condition and list visible defects (contract §4)")
async def condition(body: AiInput, p: AiCaller, c: C) -> dict:
    # Workstream C adds the "condition" task to application/ai_service.py; until that lands the
    # route answers 404 instead of failing.
    if "condition" not in get_args(Task):
        raise NotFound("Condition check is not available yet")
    return await c.ai.run(p, "condition", body)  # type: ignore[arg-type]


# ── Admin (used by oneova.web.app/admin) ─────────────────────────────────────


@admin.get("/jobs", summary="AI job monitoring")
async def admin_jobs(
    p: Reader, c: C,
    status: JobStatus | None = None, kind: JobKind | None = None,
    seller_id: Annotated[str | None, Query(pattern=r"^[A-Za-z0-9_-]{1,128}$")] = None,
    limit: Annotated[int, Query(ge=1, le=200)] = 50,
    before: datetime | None = None,
) -> dict:
    require_admin(p)
    jobs = await c.deps.jobs.list(status=status.value if status else None, kind=kind.value if kind else None,
                                  seller_id=seller_id, limit=limit, before=before)
    items = [
        j.model_dump(mode="json", include={
            "job_id", "product_id", "seller_id", "kind", "status", "progress", "stage_index", "plan",
            "cost_estimate_usd", "cost_actual_usd", "error", "created_at", "updated_at", "finished_at",
            "result_version_id", "attempts"})
        | {"waiting_callback": bool(j.current_stage and j.artifacts.get("callbacks", {}).get(j.current_stage.value))}
        for j in jobs
    ]
    return {"jobs": items, "next_before": items[-1]["created_at"] if len(items) == limit else None}


@admin.get("/system-health", summary="Service health: providers, queues, spend")
async def system_health(p: Reader, c: C) -> dict:
    require_admin(p)
    d, s = c.deps, c.settings
    providers = d.router.snapshot()
    spend = await d.usage.spend(d.day())
    depth = {pool.value: await d.queue.depth(pool) for pool in WorkerPool}
    running = len(await d.jobs.list(status=JobStatus.RUNNING.value, limit=200))
    degraded = [x["id"] for x in providers if x["enabled"] and (x["state"] != "closed" or not x["configured"])]
    return {
        "status": "degraded" if degraded or spend >= s.daily_budget_usd else "ok",
        "version": __version__,
        "env": s.env,
        "providers": providers,
        "degraded_providers": degraded,
        "queue_depth": depth,  # null for Pub/Sub: see the Cloud Monitoring dashboard
        "jobs_running": running,
        "daily_spend_usd": round(spend, 4),
        "daily_budget_usd": s.daily_budget_usd,
        "backends": {"repository": s.repository_backend, "storage": s.storage_backend, "queue": s.queue_backend,
                     "scanner": s.scanner_backend},
    }


# ── Webhooks ─────────────────────────────────────────────────────────────────


@webhooks.post("/ai", status_code=204, summary="AI completion callbacks from self-hosted model servers")
async def ai_callback(
    request: Request, c: C,
    timestamp: Annotated[str | None, Header(alias="X-Oneova-Timestamp")] = None,
    signature: Annotated[str | None, Header(alias="X-Oneova-Signature")] = None,
) -> Response:
    secret = c.settings.ai_webhook_secret
    if secret is None:
        raise NotFound("Not found")
    raw = await request.body()
    verify_signature(secret.get_secret_value(), timestamp, signature, raw)
    try:
        cb = AiCallback.model_validate_json(raw)
    except ValidationError as e:
        raise InvalidInput("Invalid callback payload", details={"errors": e.errors()[:5]}) from e
    outcome = await c.events.ai_completed(cb)
    return Response(status_code=204, headers={"X-Outcome": outcome})


@webhooks.post("/storage", status_code=204, summary="Cloud Storage object events (Pub/Sub push)")
async def storage_event(envelope: dict, _: Service, c: C) -> Response:
    try:
        msg = envelope["message"]
        attrs = {str(k): str(v) for k, v in (msg.get("attributes") or {}).items()}
        obj = json.loads(base64.b64decode(msg.get("data") or "e30=")) if msg.get("data") else {}
    except (KeyError, ValueError, TypeError, binascii.Error):
        return Response(status_code=204)  # malformed → ack
    outcome = await c.events.storage_object(attrs.get("eventType", ""), attrs, obj)
    return Response(status_code=204, headers={"X-Outcome": outcome})


# ── Scheduler ────────────────────────────────────────────────────────────────

scheduler = APIRouter(prefix="/internal/v1", include_in_schema=False)


@scheduler.post("/sweep", summary="Re-queue stages whose async AI task never called back")
async def sweep(_: Service, c: C) -> dict:
    return await c.events.sweep()
