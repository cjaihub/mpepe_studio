"""Pipeline stages and the job runner.

Each stage is idempotent and checkpoints its outputs in `job.artifacts`, so a
redelivered queue message or a crashed worker simply re-runs that one stage.
Stages are delivered through per-pool queues (light / heavy) so IO work and
GPU/CPU work scale independently.
"""

from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import Awaitable, Callable
from datetime import datetime, timedelta

from ..ai_router import AIRequest, AIResult, Capability, RoutingPolicy
from ..domain.errors import (
    AwaitingCallback,
    BudgetExhausted,
    Conflict,
    DomainError,
    InvalidInput,
    NoProviderAvailable,
    ProviderError,
    UnsafeContent,
)
from ..domain.glb import Glb
from ..domain.models import (
    GPU_SCAN_STAGES,
    STAGE_POOL,
    AssetKind,
    AssetRef,
    EditState,
    GenerationJob,
    JobError,
    JobKind,
    JobStatus,
    ModelStatus,
    ModelVersion,
    ProviderCall,
    QualityReport,
    Stage,
    VersionSource,
)
from ..infrastructure.media import IMAGE_TYPES, VIDEO_TYPES, inspect_image, sniff, thumbnail
from ..observability import metrics
from ..ports import TaskMessage
from .assets import promote
from .deps import Deps
from .quality import compose_report, structural_checks
from .quota import apply_refund, take_refund
from .scan_stages import (
    promote_splat,
    publish_scan_part,
    scan_defects,
    scan_fill,
    scan_ingest,
    scan_masks,
    scan_mesh,
    scan_poses,
    scan_splat,
    scan_texture,
)

log = logging.getLogger(__name__)

ANALYSIS_PROMPT = """You are inspecting seller photos of ONE product that will be reconstructed in 3D.
Return JSON: {"category": str, "usable_images": [indices of sharp, well-lit photos of the product],
"background": "plain"|"busy", "material_hints": [str], "issues": [str],
"estimated_dimensions_cm": [w, h, d] | null, "tips": [short tips for better photos]}.
Exclude photos that are blurry, show a different item, or are mostly background."""

MODERATION_PROMPT = """Classify whether these product photos are allowed on a general marketplace.
Return JSON: {"safe": bool, "labels": [policy labels violated, e.g. "weapon", "adult", "drugs", "hate"]}."""

REVIEW_PROMPT = """The first {photos} images are the seller's photos; the last {renders} are renders of the 3D model.
Rate how faithfully the 3D model matches the product (shape, proportions, colours, texture).
Return JSON: {{"score": 0..1, "verdict": short sentence, "tips": [short fixes for the seller]}}."""


class StageContext:
    def __init__(self, deps: Deps, job: GenerationJob, stage: Stage):
        self.deps, self.job, self.stage = deps, job, stage

    @property
    def work(self) -> str:
        return f"{self.deps.settings.work_prefix}/{self.job.job_id}/{self.stage.value}"

    async def call(self, capability: Capability, *, input_keys: list[str] | None = None,
                   payload: dict | None = None, strategy: str = "balanced", units: float | None = None,
                   output: bool = False) -> AIResult:
        output_prefix = f"{self.work}/{capability.value}" if output else None
        waiting = self._callbacks()
        entry = waiting.get(capability.value)
        if entry is not None:
            done = self._from_callback(capability, entry)
            if done is not None:
                return await self._record(capability, done)
        req = AIRequest(
            capability=capability, payload=payload or {}, input_keys=input_keys or [],
            output_prefix=output_prefix, units=units,
            policy=RoutingPolicy(strategy=strategy, region=None), trace_id=self.job.job_id,
            callback={"job_id": self.job.job_id, "stage": self.stage.value, "capability": capability.value},
        )
        started = time.perf_counter()
        try:
            result = await self.deps.router.route(req)
        except AwaitingCallback as w:
            waiting[capability.value] = {"status": "pending", "task_id": w.task_id, "provider_id": w.provider_id,
                                         "output_prefix": output_prefix, "since": self.deps.now().isoformat()}
            raise
        except DomainError as e:
            self.job.provider_calls.append(ProviderCall(
                stage=self.stage, capability=capability.value, provider_id="-", ok=False,
                latency_ms=int((time.perf_counter() - started) * 1000), error=e.message[:200]))
            raise
        return await self._record(capability, result)

    async def _record(self, capability: Capability, result: AIResult) -> AIResult:
        self.job.provider_calls.append(ProviderCall(
            stage=self.stage, capability=capability.value, provider_id=result.provider_id, ok=True,
            latency_ms=result.latency_ms, cost_usd=result.cost_usd))
        self.job.cost_actual_usd = round(self.job.cost_actual_usd + result.cost_usd, 6)
        await self.deps.usage.add_spend(self.deps.day(), result.cost_usd)
        return result

    def _callbacks(self) -> dict:
        return self.job.artifacts.setdefault("callbacks", {}).setdefault(self.stage.value, {})

    def _from_callback(self, capability: Capability, entry: dict) -> AIResult | None:
        """Use a completed async result; re-raise while still pending; drop expired/failed entries."""
        waiting = self._callbacks()
        if entry["status"] == "succeeded":
            waiting.pop(capability.value)
            return AIResult(provider_id=entry["provider_id"], output_keys=entry.get("output_keys", {}),
                            output=entry.get("output", {}), cost_usd=float(entry.get("cost_usd", 0)),
                            latency_ms=int(entry.get("latency_ms", 0)))
        if entry["status"] == "failed":
            waiting.pop(capability.value)
            raise ProviderError(f"{entry['provider_id']} task failed: {entry.get('error', '')[:200]}",
                                retryable=True)
        since = datetime.fromisoformat(entry["since"])
        if (self.deps.now() - since).total_seconds() < self.deps.settings.callback_timeout_s:
            raise AwaitingCallback(entry["task_id"], entry["provider_id"])
        waiting.pop(capability.value)  # timed out: submit again
        return None

    def optional(self, capability: Capability) -> bool:
        return capability.value in self._callbacks() or self.deps.router.available(capability)


StageHandler = Callable[[StageContext], Awaitable[None]]


# ── Stages ───────────────────────────────────────────────────────────────────


async def ingest(ctx: StageContext) -> None:
    d, job, s = ctx.deps, ctx.job, ctx.deps.settings
    images: list[str] = []
    if job.input.media_type == "video":
        data = await d.storage.get(job.input.media_keys[0])
        if sniff(data) not in VIDEO_TYPES or len(data) > s.max_video_bytes:
            raise InvalidInput("Unsupported or oversized video")
        await _scan(ctx, data, job.input.media_keys[0])
        frames = await d.frames.extract(data, s.video_max_frames)
        for i, frame in enumerate(frames):
            key = f"{ctx.work}/frame{i:03d}.jpg"
            await d.storage.put(key, frame, "image/jpeg")
            images.append(key)
    else:
        images = list(job.input.media_keys)

    sem = asyncio.Semaphore(4)

    async def check(key: str) -> dict | None:
        async with sem:
            data = await d.storage.get(key)
            if job.input.media_type == "images":
                if sniff(data) not in IMAGE_TYPES - {"image/heic"} or len(data) > s.max_image_bytes:
                    raise InvalidInput("Photos must be JPEG, PNG or WebP")
                await _scan(ctx, data, key)
            facts = await asyncio.to_thread(inspect_image, data)
            if min(facts.width, facts.height) < s.min_image_side_px:
                return None
            return {"key": key, "w": facts.width, "h": facts.height, "dhash": facts.dhash}

    checked = await asyncio.gather(*(check(k) for k in images))
    facts = [f for f in checked if f]
    minimum = 3 if job.input.media_type == "video" else s.min_images
    if len(facts) < minimum:
        raise InvalidInput(
            f"Only {len(facts)} photos are sharp and large enough (need {minimum}, "
            f"at least {s.min_image_side_px}px on the short side)")
    similar = await d.fingerprints.find_similar([f["dhash"] for f in facts], s.near_duplicate_distance)
    flags = [{"type": "similar_listing", "product_id": pid, "same_seller": sid == job.seller_id}
             for pid, sid in similar if pid != job.product_id]
    if any(not f["same_seller"] for f in flags):
        await d.audit.record("system", "duplicate_media_suspected", job.product_id, "flagged",
                             {"job_id": job.job_id, "matches": [f["product_id"] for f in flags][:5]})
    job.artifacts.update({"images": [f["key"] for f in facts], "image_facts": facts, "flags": flags})


async def _scan(ctx: StageContext, data: bytes, key: str) -> None:
    info = await ctx.deps.storage.stat(key)
    if info and info.generation and await ctx.deps.scans.is_clean(key, info.generation):
        return  # already scanned on upload (storage webhook), same object generation
    result = await ctx.deps.scanner.scan(data)
    if not result.clean:
        await ctx.deps.audit.record("system", "malware_detected", ctx.job.product_id, "blocked",
                                    {"key": key, "signature": result.signature})
        await ctx.deps.storage.delete(key)
        raise UnsafeContent("A file failed the security scan and was removed")
    if info and info.generation:
        await ctx.deps.scans.mark_clean(key, info.generation)


async def analyze(ctx: StageContext) -> None:
    job = ctx.job
    images = job.artifacts["images"]
    sample = images[:12]
    moderation_task = ctx.call(Capability.CONTENT_MODERATION, input_keys=sample,
                               payload={"prompt": MODERATION_PROMPT, "json": True}, strategy="cheapest",
                               units=len(sample))
    if ctx.optional(Capability.IMAGE_ANALYSIS):
        analysis_task = ctx.call(Capability.IMAGE_ANALYSIS, input_keys=images,
                                 payload={"prompt": ANALYSIS_PROMPT, "json": True}, strategy="balanced",
                                 units=len(images))
        moderation, analysis = await asyncio.gather(moderation_task, analysis_task)
        result = analysis.output.get("json") or {}
    else:
        moderation, result = await moderation_task, {}
    verdict = moderation.output.get("json") or {}
    if verdict.get("safe") is not True:
        await ctx.deps.audit.record("system", "moderation_rejected", job.product_id, "blocked",
                                    {"labels": verdict.get("labels", [])})
        raise UnsafeContent("These photos can't be used for a 3D model under marketplace rules",
                            details={"labels": verdict.get("labels", [])})
    usable_idx = [i for i in result.get("usable_images", range(len(images))) if isinstance(i, int)
                  and 0 <= i < len(images)]
    usable = [images[i] for i in usable_idx] or images
    if len(usable) < 3:
        raise InvalidInput("Not enough clear photos of the product",
                           details={"tips": result.get("tips", [])[:5]})
    job.artifacts["usable_images"] = usable
    job.artifacts["analysis"] = {k: result.get(k) for k in
                                 ("category", "background", "material_hints", "issues",
                                  "estimated_dimensions_cm", "tips") if k in result}


async def generate(ctx: StageContext) -> None:
    job = ctx.job
    usable = job.artifacts["usable_images"]
    analysis = job.artifacts.get("analysis", {})
    res = await ctx.call(
        Capability.IMAGE_TO_3D, input_keys=usable[:8], strategy="best_quality", output=True, units=len(usable[:8]),
        payload={"category": analysis.get("category"), "texture_size": 2048, "remove_background": True,
                 "dimensions_cm": analysis.get("estimated_dimensions_cm")},
    )
    key = res.output_keys.get("glb")
    if not key:
        raise ProviderError("3D generator returned no mesh", retryable=True)
    _assert_glb(await ctx.deps.storage.get(key))
    job.artifacts["mesh"] = key


def _assert_glb(data: bytes) -> None:
    try:
        stats = Glb.parse(data).stats()
    except InvalidInput as e:
        raise ProviderError(f"Generator produced an invalid GLB: {e}", retryable=True) from e
    if stats.triangles == 0:
        raise ProviderError("Generator produced an empty mesh", retryable=True)


async def _mesh_step(ctx: StageContext, capability: Capability, extra_inputs: list[str] | None = None) -> None:
    if not ctx.optional(capability):
        ctx.job.skipped_stages.append(ctx.stage)
        return
    res = await ctx.call(capability, input_keys=[ctx.job.artifacts["mesh"], *(extra_inputs or [])],
                         output=True, strategy="balanced")
    key = res.output_keys.get("glb")
    if key:
        _assert_glb(await ctx.deps.storage.get(key))
        ctx.job.artifacts["mesh"] = key


async def repair(ctx: StageContext) -> None:
    await _mesh_step(ctx, Capability.MESH_REPAIR)


async def texture(ctx: StageContext) -> None:
    await _mesh_step(ctx, Capability.TEXTURE_ENHANCEMENT, ctx.job.artifacts.get("usable_images", [])[:4])


async def optimize(ctx: StageContext) -> None:
    job, s = ctx.job, ctx.deps.settings
    if not ctx.optional(Capability.MESH_OPTIMIZATION):
        job.skipped_stages.append(ctx.stage)
        job.artifacts["lods"] = [job.artifacts["mesh"]]
        return
    res = await ctx.call(Capability.MESH_OPTIMIZATION, input_keys=[job.artifacts["mesh"]], output=True,
                         payload={"lod_ratios": s.lod_ratios}, strategy="fastest")
    lods = res.output_keys.get("lods") or []
    if not lods:
        raise ProviderError("Optimizer returned no LODs", retryable=True)
    job.artifacts["lods"] = lods


async def validate(ctx: StageContext) -> None:
    d, job, s = ctx.deps, ctx.job, ctx.deps.settings
    lod0 = await d.storage.get(job.artifacts["lods"][0])
    checks, stats = await asyncio.to_thread(
        structural_checks, lod0, max_triangles=s.max_triangles_lod0, max_bytes=s.max_glb_bytes_lod0)
    if not checks[0].passed:
        raise ProviderError("Optimized model is not a valid GLB", retryable=False)
    previews: list[str] = []
    if ctx.optional(Capability.PREVIEW_RENDER):
        res = await ctx.call(Capability.PREVIEW_RENDER, input_keys=[job.artifacts["mesh"]], output=True,
                             payload={"views": 3, "size": 1024}, strategy="fastest")
        previews = list(res.output_keys.get("previews") or [])
        if res.output_keys.get("thumbnail"):
            job.artifacts["thumbnail"] = res.output_keys["thumbnail"]
    job.artifacts["previews"] = previews
    ai_score = ai_verdict = None
    tips: list[str] = list(job.artifacts.get("analysis", {}).get("tips") or [])
    photos = job.artifacts.get("usable_images", [])[:4]
    if previews and photos and ctx.optional(Capability.QUALITY_VERIFICATION):
        try:
            res = await ctx.call(Capability.QUALITY_VERIFICATION, input_keys=photos + previews,
                                 payload={"prompt": REVIEW_PROMPT.format(photos=len(photos), renders=len(previews)),
                                          "json": True},
                                 strategy="balanced", units=len(photos) + len(previews))
            review = res.output.get("json") or {}
            ai_score = float(review.get("score")) if review.get("score") is not None else None
            ai_verdict = review.get("verdict")
            tips = list(review.get("tips") or []) + tips
        except (ProviderError, NoProviderAvailable, ValueError, TypeError):
            log.warning("AI quality review unavailable; using structural score", extra={"job_id": job.job_id})
    report = compose_report(checks, ai_score, ai_verdict, tips, s.quality_threshold)
    metrics.QUALITY_SCORE.observe(report.score)
    job.artifacts["quality"] = report.model_dump(mode="json")
    job.artifacts["mesh_stats"] = stats


async def export(ctx: StageContext) -> None:
    d, job = ctx.deps, ctx.job
    wanted = set(job.input.export_formats or ["usdz"])
    entitlement = await d.entitlements.for_seller(job.seller_id)
    if "usdz" in wanted and entitlement.allow_usdz and ctx.optional(Capability.FORMAT_CONVERSION):
        res = await ctx.call(Capability.FORMAT_CONVERSION, input_keys=[job.artifacts["mesh"]], output=True,
                             payload={"format": "usdz"}, strategy="fastest")
        if res.output_keys.get("usdz"):
            job.artifacts["usdz"] = res.output_keys["usdz"]
    elif "usdz" in wanted and job.kind == JobKind.EXPORT:
        raise NoProviderAvailable("USDZ export is not available right now")
    if job.kind != JobKind.EXPORT and not job.artifacts.get("thumbnail"):
        source = (job.artifacts.get("previews") or job.artifacts.get("usable_images") or [None])[0]
        if source:
            thumb = await asyncio.to_thread(thumbnail, await d.storage.get(source), 512)
            key = f"{ctx.work}/thumbnail.webp"
            await d.storage.put(key, thumb, "image/webp")
            job.artifacts["thumbnail"] = key


async def finalize(ctx: StageContext) -> None:
    d, job = ctx.deps, ctx.job
    pid = job.product_id
    if job.kind == JobKind.EXPORT:
        await _attach_exports(ctx)
        return
    lods = job.artifacts["lods"]
    assets: list[AssetRef] = []
    for i, key in enumerate(lods):
        assets.append(await promote(d, pid, key, AssetKind.GLB, lod=i))
    if job.artifacts.get("usdz"):
        assets.append(await promote(d, pid, job.artifacts["usdz"], AssetKind.USDZ))
    for key in job.artifacts.get("previews", []):
        assets.append(await promote(d, pid, key, AssetKind.PREVIEW, ext=key.rsplit(".", 1)[-1],
                                    content_type="image/png" if key.endswith(".png") else "image/webp"))
    if job.artifacts.get("thumbnail"):
        tkey = job.artifacts["thumbnail"]
        assets.append(await promote(d, pid, tkey, AssetKind.THUMBNAIL, ext=tkey.rsplit(".", 1)[-1],
                                    content_type="image/png" if tkey.endswith(".png") else "image/webp"))
    if job.kind == JobKind.SCAN:
        assets += await promote_splat(ctx)

    base = None
    if job.input.base_version_id:
        base = await d.versions.get(pid, job.input.base_version_id, part_id=job.part_id)
    if base:
        # Carry over what this job didn't regenerate (USDZ only when geometry is unchanged in kind).
        produced = {a.kind for a in assets}
        carry = {AssetKind.THUMBNAIL, AssetKind.PREVIEW} | ({AssetKind.USDZ} if job.kind == JobKind.COMPRESS else set())
        assets += [a for a in (base.rendered_assets or base.base_assets) if a.kind in carry - produced]
    edit_state = EditState(lighting=base.edit_state.lighting, camera=base.edit_state.camera) if base else EditState()
    source = {JobKind.GENERATE: VersionSource.GENERATION, JobKind.REGENERATE: VersionSource.REGENERATE,
              JobKind.IMPROVE: VersionSource.AI_IMPROVE, JobKind.COMPRESS: VersionSource.COMPRESS,
              JobKind.SCAN: VersionSource.SCAN}[job.kind]
    analysis = dict(job.artifacts.get("analysis") or (base.analysis if base else {}))
    analysis["mesh_stats"] = job.artifacts.get("mesh_stats", {})
    analysis["flags"] = job.artifacts.get("flags", [])
    if job.kind == JobKind.SCAN:
        analysis["scan"] = {k: job.artifacts.get(k) for k in (
            "scan_id", "scan_check", "not_filmed_ratio", "gap_filled", "registered_frames", "pose_source")}

    for _ in range(5):  # optimistic concurrency retry
        model = await d.models.get(pid, job.part_id)
        if model is None:
            raise Conflict("Model record missing")
        rev = model.revision
        version = ModelVersion(
            product_id=pid, part_id=job.part_id, number=model.next_version_number(), source=source,
            parent_version_id=job.input.base_version_id, base_assets=assets, edit_state=edit_state,
            quality=QualityReport.model_validate(job.artifacts["quality"]), analysis=analysis,
            created_by=job.seller_id,
        )
        model.draft_version_id = version.version_id
        model.active_job_id = None
        model.status = ModelStatus.PUBLISHED if model.published_version_id else ModelStatus.DRAFT_READY
        if job.kind in (JobKind.GENERATE, JobKind.REGENERATE):
            model.source_media_keys = job.input.media_keys
            model.media_fingerprint = job.artifacts.get("media_fingerprint")
            model.product_revision = job.artifacts.get("product_revision")
        try:
            await d.versions.save(version)
            await d.models.save(model, rev)
            break
        except Conflict:
            await d.versions.delete(pid, version.version_id, part_id=job.part_id)
            continue
    else:
        raise Conflict("Could not save the new version", details={"retryable": True})

    if job.kind in (JobKind.GENERATE, JobKind.REGENERATE) and job.artifacts.get("media_fingerprint"):
        await d.fingerprints.put(job.artifacts["media_fingerprint"], pid, job.seller_id)
        await d.fingerprints.put_perceptual(pid, job.seller_id,
                                            [f["dhash"] for f in job.artifacts.get("image_facts", [])])
    job.result_version_id = version.version_id
    passed = version.quality.passed if version.quality else False
    if job.kind == JobKind.SCAN:
        published = await publish_scan_part(ctx, version)
        await d.notifier.notify(
            job.seller_id,
            "Your 3D scan is live" if published else "Your 3D scan needs a look",
            "Buyers can now turn it around and see every detail." if published
            else "It didn't pass the quality check yet. Open it to see tips.",
            {"type": "three_d_scan_ready", "productId": pid, "partId": job.part_id, "versionId": version.version_id,
             "jobId": job.job_id, "deepLink": f"/shops/product/model?id={pid}"},
        )
        return
    await d.notifier.notify(
        job.seller_id,
        "Your 3D model is ready" if passed else "Your 3D model needs a look",
        "Preview it and publish when you're happy." if passed
        else "It didn't pass the quality check yet. Open it to see tips.",
        {"type": "three_d_ready", "productId": pid, "versionId": version.version_id, "jobId": job.job_id,
         "deepLink": f"/shops/product/model?id={pid}"},
    )


async def _attach_exports(ctx: StageContext) -> None:
    d, job = ctx.deps, ctx.job
    if not job.artifacts.get("usdz"):
        return
    asset = await promote(d, job.product_id, job.artifacts["usdz"], AssetKind.USDZ)
    version = await d.versions.get(job.product_id, job.input.base_version_id)
    if version is None:
        raise Conflict("Version was deleted during export")
    version.rendered_assets = [a for a in version.rendered_assets if a.kind != AssetKind.USDZ] + [asset]
    if not version.edit_state.materials:
        version.base_assets = [a for a in version.base_assets if a.kind != AssetKind.USDZ] + [asset]
    await d.versions.save(version)
    job.result_version_id = version.version_id
    model = await d.models.get(job.product_id, job.part_id)
    if model and model.active_job_id == job.job_id:
        model.active_job_id = None
        await d.models.save(model, model.revision)


HANDLERS: dict[Stage, StageHandler] = {
    Stage.INGEST: ingest,
    Stage.ANALYZE: analyze,
    Stage.GENERATE: generate,
    Stage.REPAIR: repair,
    Stage.TEXTURE: texture,
    Stage.OPTIMIZE: optimize,
    Stage.VALIDATE: validate,
    Stage.EXPORT: export,
    Stage.FINALIZE: finalize,
    Stage.SCAN_INGEST: scan_ingest,
    Stage.SCAN_MASKS: scan_masks,
    Stage.SCAN_POSES: scan_poses,
    Stage.SCAN_SPLAT: scan_splat,
    Stage.SCAN_MESH: scan_mesh,
    Stage.SCAN_TEXTURE: scan_texture,
    Stage.SCAN_DEFECTS: scan_defects,
    Stage.SCAN_FILL: scan_fill,
}


async def _budget_gate(deps: Deps) -> None:
    """Kill switch for long GPU stages: when today's platform spend hit the budget, stop before
    starting more GPU minutes. The job fails resumable ("Retry" continues from this stage)."""
    if await deps.usage.spend(deps.day()) >= deps.settings.daily_budget_usd:
        raise BudgetExhausted("3D scans are busy right now; tap retry later to continue",
                              details={"retry_after_s": 3600})


# ── Runner ───────────────────────────────────────────────────────────────────


class JobRunner:
    """Executes one stage per queue message. Returns "ack" or "retry" (→ HTTP 2xx / 5xx for Pub/Sub)."""

    def __init__(self, deps: Deps, handlers: dict[Stage, StageHandler] | None = None):
        self.deps = deps
        self.handlers = handlers or HANDLERS

    async def handle(self, msg: TaskMessage) -> str:
        d = self.deps
        job = await d.jobs.get(msg.job_id)
        if job is None or job.status.terminal:
            return "ack"
        try:
            stage = Stage(msg.stage)
        except ValueError:
            return "ack"
        if job.current_stage != stage:
            return "ack"  # duplicate / stale delivery
        now = d.now()
        if job.lease_until and job.lease_until > now:
            return "retry"  # another worker holds this stage
        attempts = job.attempts.get(stage.value, 0) + 1
        job.attempts[stage.value] = attempts
        job.status = JobStatus.RUNNING
        job.started_at = job.started_at or now
        job.lease_until = now + timedelta(seconds=d.settings.stage_lease_s)
        try:
            job = await d.jobs.save(job, job.revision)
        except Conflict:
            return "retry"

        ctx = StageContext(d, job, stage)
        started = time.perf_counter()
        try:
            if stage in GPU_SCAN_STAGES:
                await _budget_gate(d)
            await asyncio.wait_for(self.handlers[stage](ctx), timeout=d.settings.stage_lease_s - 30)
        except AwaitingCallback:
            # Park the stage: the AI webhook (or the sweeper after a timeout) re-queues it.
            job.attempts[stage.value] = attempts - 1
            job.lease_until = None
            try:
                await d.jobs.save(job, job.revision)
            except Conflict:
                return "retry"
            return "ack"
        except Exception as e:  # noqa: BLE001 — classified below
            elapsed = time.perf_counter() - started
            metrics.STAGE_DURATION.labels(stage.value, "error").observe(elapsed)
            return await self._on_error(job, stage, e, attempts)
        metrics.STAGE_DURATION.labels(stage.value, "ok").observe(time.perf_counter() - started)

        job.stage_index += 1
        job.lease_until = None
        nxt = job.current_stage
        if nxt is None:
            job.status = JobStatus.SUCCEEDED
            job.finished_at = d.now()
        job.recompute_progress()
        try:
            job = await d.jobs.save(job, job.revision)
        except Conflict:
            # Cancelled while running: keep the cancellation, drop the result.
            return "ack"
        if nxt is not None:
            await d.queue.publish(STAGE_POOL[nxt], TaskMessage(job_id=job.job_id, stage=nxt.value))
        else:
            self._finished_metrics(job)
            await self._clean_work(job)
        return "ack"

    async def _clean_work(self, job: GenerationJob) -> None:
        """Intermediate files are promoted to content-addressed assets on success; drop the rest.
        Failed jobs keep theirs so a retry can resume (lifecycle rule removes them later)."""
        try:
            for blob in await self.deps.storage.list(f"{self.deps.settings.work_prefix}/{job.job_id}/"):
                await self.deps.storage.delete(blob.key)
        except Exception:  # noqa: BLE001 — best effort
            log.warning("work cleanup failed", extra={"job_id": job.job_id})

    async def _on_error(self, job: GenerationJob, stage: Stage, e: Exception, attempts: int) -> str:
        d = self.deps
        retryable = isinstance(e, TimeoutError | OSError) or (isinstance(e, DomainError) and e.retryable)
        if isinstance(e, Conflict) and e.details.get("retryable"):
            retryable = True
        log.warning("stage failed", extra={"job_id": job.job_id, "stage": stage.value, "attempt": attempts,
                                           "retryable": retryable, "error": f"{type(e).__name__}: {e}"})
        current = await d.jobs.get(job.job_id)
        if current is None or current.status.terminal:
            return "ack"
        current.lease_until = None
        current.provider_calls = job.provider_calls
        current.cost_actual_usd = job.cost_actual_usd
        if retryable and attempts < d.settings.max_stage_attempts:
            await d.jobs.save(current, current.revision)
            return "retry"
        code = e.code if isinstance(e, DomainError) else "internal_error"
        message = e.message if isinstance(e, DomainError) and not isinstance(e, ProviderError) else (
            "We couldn't build a 3D model this time. You haven't been charged; please try again.")
        current.status = JobStatus.FAILED
        current.error = JobError(code=code, message=message, retryable=retryable)
        if isinstance(e, DomainError) and e.details.get("tips"):
            current.artifacts["tips"] = e.details["tips"]
        current.finished_at = d.now()
        refund = take_refund(current)
        await d.jobs.save(current, current.revision)
        await apply_refund(d, current, refund)
        await self._release(current)
        await d.notifier.notify(current.seller_id, "3D model couldn't be created", message,
                                {"type": "three_d_failed", "productId": current.product_id, "jobId": current.job_id,
                                 "deepLink": f"/shops/product/edit?id={current.product_id}"})
        self._finished_metrics(current)
        return "ack"

    async def _release(self, job: GenerationJob) -> None:
        d = self.deps
        for _ in range(3):
            model = await d.models.get(job.product_id, job.part_id)
            if model is None or model.active_job_id != job.job_id:
                return
            model.active_job_id = None
            if model.status == ModelStatus.GENERATING:
                model.status = ModelStatus.FAILED
            try:
                await d.models.save(model, model.revision)
                return
            except Conflict:
                continue

    @staticmethod
    def _finished_metrics(job: GenerationJob) -> None:
        metrics.JOBS.labels(job.kind.value, job.status.value).inc()
        if job.started_at and job.finished_at:
            metrics.JOB_DURATION.labels(job.kind.value, job.status.value).observe(
                (job.finished_at - job.started_at).total_seconds())
        metrics.GENERATION_COST.labels(job.kind.value).observe(job.cost_actual_usd)
