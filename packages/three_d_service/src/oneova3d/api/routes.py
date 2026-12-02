"""HTTP routes: /api/v1/3d/* (sellers & buyers) and /internal/v1/* (workers & admins)."""

from __future__ import annotations

import base64
import binascii
import json
from typing import Annotated

from fastapi import APIRouter, File, Form, Response, UploadFile, status
from fastapi.responses import JSONResponse

from ..application.access import owned_product, require_admin
from ..application.assets import manifest
from ..application.editor import EditPatch
from ..application.generation import JobTicket
from ..domain.errors import InvalidInput, NotFound, RateLimited
from ..domain.models import JobKind, PartKind
from ..ports import TaskMessage
from .dependencies import (
    C,
    Generator,
    IdemKey,
    IfMatch,
    JobId,
    ProductId,
    Reader,
    ScanId,
    Service,
    VersionId,
    Writer,
)
from .schemas import (
    CreateJobRequest,
    EstimateResponse,
    ExportRequest,
    MaterialsRequest,
    ModelPatchRequest,
    PublishRequest,
    RevertRequest,
    SaveEditsRequest,
    ScanStartRequest,
    TextureFromStorageRequest,
)

api = APIRouter(prefix="/api/v1/3d")
internal = APIRouter(prefix="/internal/v1", include_in_schema=False)


def _ticket(t: JobTicket) -> JSONResponse:
    body = {
        "decision": t.decision.action,
        "reason": t.decision.reason,
        "estimate_usd": t.decision.estimate_usd,
        "job": t.job.model_dump(mode="json", exclude={"lease_until", "idempotency_key"}) if t.job else None,
        "version_id": t.version_id,
    }
    code = status.HTTP_202_ACCEPTED if t.job and not t.job.status.terminal else status.HTTP_200_OK
    headers = {"Location": f"/api/v1/3d/jobs/{t.job.job_id}"} if t.job else {}
    return JSONResponse(body, status_code=code, headers=headers)


def _etag(response: Response, revision: int) -> None:
    response.headers["ETag"] = f'"{revision}"'


# ── Generation jobs ───────────────────────────────────────────────────────────


@api.post("/generate", status_code=202, summary="Create a 3D generation job from uploaded photos or a video")
async def create_job(body: CreateJobRequest, p: Generator, c: C, idem: IdemKey) -> JSONResponse:
    ticket = await c.generation.create(p, body.product_id, body.media_paths, body.media_type,
                                       idempotency_key=idem, language=body.language)
    return _ticket(ticket)


@api.get("/jobs/{job_id}", summary="Job status and progress")
async def get_job(job_id: JobId, p: Reader, c: C) -> dict:
    job = await c.generation.get(p, job_id)
    return job.model_dump(mode="json", exclude={"lease_until", "idempotency_key", "artifacts"}) | {
        "tips": job.artifacts.get("tips") or job.artifacts.get("analysis", {}).get("tips", []),
    }


@api.delete("/jobs/{job_id}", summary="Cancel generation (quota is refunded)")
async def cancel_job(job_id: JobId, p: Writer, c: C) -> dict:
    job = await c.generation.cancel(p, job_id)
    return {"job_id": job.job_id, "status": job.status.value}


@api.post("/jobs/{job_id}/retry", status_code=202, summary="Retry a failed generation from the stage that failed")
async def retry_job(job_id: JobId, p: Generator, c: C) -> JSONResponse:
    return _ticket(await c.generation.retry(p, job_id))


@api.get("/products/{product_id}/estimate", response_model=EstimateResponse)
async def estimate(product_id: ProductId, p: Reader, c: C, kind: JobKind = JobKind.GENERATE,
                   images: int = 10) -> EstimateResponse:
    product = await owned_product(c.deps, p, product_id)
    ent = await c.deps.entitlements.for_seller(product.seller_id)
    return EstimateResponse(
        kind=kind.value, estimate_usd=c.generation.cost.estimate(kind, max(1, min(images, 20))),
        monthly_generations=ent.monthly_generations,
        used_this_month=await c.deps.usage.used(product.seller_id, c.deps.period()),
    )


# ── Live scan (contract §3) ──────────────────────────────────────────────────


@api.post("/scans", status_code=201, summary="Start a live scan: get the scan id and the upload folder")
async def start_scan(body: ScanStartRequest, p: Writer, c: C) -> dict:
    return await c.scans.start(p, body.product_id, PartKind(body.part_kind), body.part_label)


@api.post("/scans/{scan_id}/submit", status_code=202, summary="Build the 3D model from the uploaded scan")
async def submit_scan(scan_id: ScanId, p: Generator, c: C, idem: IdemKey) -> JSONResponse:
    return _ticket(await c.scans.submit(p, scan_id, idempotency_key=idem))


@api.get("/scans/{scan_id}", summary="Scan status (progress lives on three_d_jobs/{jobId})")
async def scan_status(scan_id: ScanId, p: Reader, c: C) -> dict:
    return await c.scans.status(p, scan_id)


# ── Buyer: published model ───────────────────────────────────────────────────


@api.get("/models/{product_id}", summary="Published 3D model manifest for the product page")
async def published_model(product_id: ProductId, p: Reader, c: C, response: Response) -> dict:
    model = await c.deps.models.get(product_id)
    if model is None or not model.published_version_id:
        raise NotFound("No 3D model for this product")
    version = await c.deps.versions.get(product_id, model.published_version_id)
    if version is None:
        raise NotFound("No 3D model for this product")
    response.headers["Cache-Control"] = "private, max-age=300"
    return await manifest(c.deps, version, public=True)


# ── Seller: editor ───────────────────────────────────────────────────────────


@api.get("/models/{product_id}/editor", summary="Load the editable model")
async def open_editor(product_id: ProductId, p: Reader, c: C, response: Response) -> dict:
    view = await c.editor.open(p, product_id)
    _etag(response, view["revision"])
    response.headers["Cache-Control"] = "no-store"
    return view


async def _save(c, p, product_id: str, rev: int | None, patch: EditPatch, response: Response) -> dict:
    model, version = await c.editor.save(p, product_id, rev, patch)
    _etag(response, model.revision)
    from ..application.editor import _version_view

    return {"revision": model.revision, "version": _version_view(version)}


@api.patch("/models/{product_id}", summary="Save edits, or replace/regenerate the model")
async def patch_model(product_id: ProductId, body: ModelPatchRequest, p: Writer, c: C, rev: IfMatch,
                      response: Response):
    if body.action == "regenerate":
        await _generation_limit(c, p)
        return _ticket(await c.editor.ai_regenerate(p, product_id))
    if body.action == "replace":
        await _generation_limit(c, p)
        return _ticket(await c.generation.create(p, product_id, body.media_paths or [],
                                                 body.media_type or "images", kind=JobKind.GENERATE))
    patch = EditPatch(**body.model_dump(exclude_unset=True, exclude={"action", "media_type", "media_paths"}))
    return await _save(c, p, product_id, rev, patch, response)


async def _generation_limit(c, p) -> None:
    allowed, retry = await c.rate_limiter.hit(f"generate:{p.uid}", c.settings.rl_generate_per_hour, 3600)
    if not allowed:
        raise RateLimited("Too many 3D jobs; try again later", retry_after_s=retry)


@api.delete("/models/{product_id}", status_code=204, summary="Delete the generated model and all its versions")
async def delete_model(product_id: ProductId, p: Writer, c: C) -> Response:
    await c.generation.delete_model(p, product_id)
    return Response(status_code=204)


@api.patch("/models/{product_id}/materials", summary="Edit materials")
async def edit_materials(product_id: ProductId, body: MaterialsRequest, p: Writer, c: C, rev: IfMatch,
                         response: Response) -> dict:
    return await _save(c, p, product_id, rev, EditPatch(materials=body.materials), response)


@api.patch("/models/{product_id}/lighting", summary="Adjust preview lighting")
async def edit_lighting(product_id: ProductId, body: SaveEditsRequest, p: Writer, c: C, rev: IfMatch,
                        response: Response) -> dict:
    if body.lighting is None:
        raise InvalidInput("lighting is required")
    return await _save(c, p, product_id, rev, EditPatch(lighting=body.lighting), response)


@api.patch("/models/{product_id}/camera", summary="Save the default viewing angle")
async def edit_camera(product_id: ProductId, body: SaveEditsRequest, p: Writer, c: C, rev: IfMatch,
                      response: Response) -> dict:
    if body.camera is None:
        raise InvalidInput("camera is required")
    return await _save(c, p, product_id, rev, EditPatch(camera=body.camera), response)


@api.post("/models/{product_id}/textures", summary="Upload or replace a material's base-colour texture")
async def upload_texture(product_id: ProductId, p: Writer, c: C, rev: IfMatch, response: Response,
                         file: Annotated[UploadFile, File()],
                         material_index: Annotated[int, Form(ge=0, le=255)] = 0) -> dict:
    limit = c.settings.max_texture_bytes
    data = await file.read(limit + 1)
    if len(data) > limit:
        raise InvalidInput(f"Texture must be under {limit // 2**20} MB")
    model, version = await c.editor.upload_texture(p, product_id, rev, material_index, data)
    _etag(response, model.revision)
    from ..application.editor import _version_view

    return {"revision": model.revision, "version": _version_view(version)}


@api.post("/models/{product_id}/textures/from-storage", summary="Use a texture already in the product's folder")
async def texture_from_storage(product_id: ProductId, body: TextureFromStorageRequest, p: Writer, c: C, rev: IfMatch,
                               response: Response) -> dict:
    model, version = await c.editor.upload_texture_from_path(p, product_id, rev, body.material_index,
                                                             body.storage_path)
    _etag(response, model.revision)
    from ..application.editor import _version_view

    return {"revision": model.revision, "version": _version_view(version)}


@api.post("/models/{product_id}/preview", summary="Build a temporary preview of the current draft")
async def preview(product_id: ProductId, p: Writer, c: C) -> dict:
    return await c.editor.preview(p, product_id)


@api.post("/models/{product_id}/publish", summary="Publish the approved version")
async def publish(product_id: ProductId, p: Writer, c: C, rev: IfMatch,
                  body: PublishRequest | None = None) -> dict:
    body = body or PublishRequest()
    version = await c.editor.publish(p, product_id, rev, body.version_id, body.override_quality)
    return await manifest(c.deps, version, public=True)


@api.post("/models/{product_id}/revert", summary="Restore a previous version")
async def revert(product_id: ProductId, p: Writer, c: C, rev: IfMatch, body: RevertRequest | None = None) -> dict:
    body = body or RevertRequest()
    version = await c.editor.revert(p, product_id, rev, body.version_id, body.publish)
    from ..application.editor import _version_view

    return _version_view(version)


@api.get("/models/{product_id}/versions", summary="List saved versions")
async def list_versions(product_id: ProductId, p: Reader, c: C, limit: int = 50) -> dict:
    return {"versions": await c.editor.versions(p, product_id, max(1, min(limit, 200)))}


@api.delete("/models/{product_id}/versions/{version_id}", status_code=204, summary="Delete an old version")
async def delete_version(product_id: ProductId, version_id: VersionId, p: Writer, c: C) -> Response:
    await c.editor.delete_version(p, product_id, version_id)
    return Response(status_code=204)


@api.post("/models/{product_id}/ai/improve", status_code=202, summary="AI improves the current model")
async def ai_improve(product_id: ProductId, p: Generator, c: C) -> JSONResponse:
    return _ticket(await c.editor.ai_improve(p, product_id))


@api.post("/models/{product_id}/ai/regenerate", status_code=202, summary="Regenerate from the original photos")
async def ai_regenerate(product_id: ProductId, p: Generator, c: C) -> JSONResponse:
    return _ticket(await c.editor.ai_regenerate(p, product_id))


@api.post("/models/{product_id}/compress", status_code=202, summary="Optimize the model after editing")
async def compress(product_id: ProductId, p: Writer, c: C) -> JSONResponse:
    return _ticket(await c.editor.compress(p, product_id))


@api.post("/models/{product_id}/export", summary="Export GLB / USDZ (202 when a conversion job is needed)")
async def export(product_id: ProductId, body: ExportRequest, p: Writer, c: C) -> JSONResponse:
    result = await c.editor.export(p, product_id, list(body.formats), body.version_id)
    return JSONResponse(result, status_code=200 if result["ready"] else 202)


# ── Internal: workers, health, admin ─────────────────────────────────────────


@internal.post("/tasks/{pool}", summary="Pub/Sub push endpoint (one per worker pool)")
async def run_task(pool: str, envelope: dict, _: Service, c: C) -> Response:
    try:
        msg = envelope["message"]
        data = json.loads(base64.b64decode(msg["data"]))
        task = TaskMessage(job_id=str(data["job_id"]), stage=str(data["stage"]),
                           attempt=int(msg.get("deliveryAttempt") or data.get("attempt", 1)))
    except (KeyError, ValueError, TypeError, binascii.Error):
        return Response(status_code=204)  # malformed → ack so it isn't redelivered forever
    outcome = await c.runner.handle(task)
    return Response(status_code=204 if outcome == "ack" else 503)


@internal.get("/providers")
async def providers(p: Reader, c: C) -> dict:
    require_admin(p)
    return {"providers": c.deps.router.snapshot(), "daily_spend_usd": await c.deps.usage.spend(c.deps.day())}


@internal.post("/providers/{provider_id}/{action}")
async def toggle_provider(provider_id: str, action: str, p: Writer, c: C) -> dict:
    require_admin(p)
    if action not in ("enable", "disable"):
        raise InvalidInput("action must be enable or disable")
    try:
        c.deps.router.set_disabled(provider_id, action == "disable")
    except KeyError as e:
        raise NotFound("Unknown provider") from e
    await c.deps.audit.record(p.uid, f"provider.{action}", provider_id)
    return {"id": provider_id, "disabled": action == "disable"}
