"""Use cases: start, inspect and cancel 3D jobs."""

from __future__ import annotations

import asyncio
import hashlib
import posixpath
from datetime import timedelta

from pydantic import BaseModel

from ..domain.errors import BudgetExhausted, Conflict, EntitlementRequired, InvalidInput, NotFound
from ..domain.models import (
    JOB_PLANS,
    MAIN_PART,
    STAGE_POOL,
    AssetKind,
    GenerationJob,
    JobInput,
    JobKind,
    JobStatus,
    Model3D,
    ModelStatus,
    ModelVersion,
    Principal,
    ProductRef,
    VersionSource,
)
from ..observability import metrics
from ..ports import TaskMessage
from .access import can_view_job, owned_product
from .cost_engine import QUOTA_KINDS, CostDecision, SmartCostEngine
from .deps import Deps
from .media_rules import IMAGE_TYPES_DECLARED, VIDEO_TYPES_DECLARED
from .quota import apply_refund, take_refund

# Scan facts copied onto the job (and back on a restart).
SCAN_META = ("scan_id", "part_kind", "part_label")
NON_RESUMABLE = {"invalid_input", "unsafe_content", "entitlement_required"}
WORK_FILES_DAYS = 7  # three_d/work/ lifecycle rule (docs/shops3d/ai-3d/deployment.md)


class JobTicket(BaseModel):
    decision: CostDecision
    job: GenerationJob | None = None
    version_id: str | None = None


def media_fingerprint(md5s: list[str]) -> str:
    return hashlib.sha256("|".join(sorted(md5s)).encode()).hexdigest()


class GenerationService:
    def __init__(self, deps: Deps):
        self.deps = deps
        self.cost = SmartCostEngine(deps)

    # ── Seller: create from uploaded media ─────────────────────────────
    async def create(
        self,
        principal: Principal,
        product_id: str,
        media_keys: list[str],
        media_type: str,
        *,
        idempotency_key: str | None = None,
        kind: JobKind = JobKind.GENERATE,
        language: str = "en",
    ) -> JobTicket:
        d = self.deps
        product = await owned_product(d, principal, product_id)
        if idempotency_key:
            existing = await d.jobs.find_by_idempotency_key(product.seller_id, idempotency_key)
            if existing:
                return JobTicket(decision=CostDecision(action="join_active_job", reason="idempotent replay",
                                                       job_id=existing.job_id), job=existing)
        if not media_keys and media_type == "images":
            media_keys = product.image_keys  # default: the photos already on the product
        infos = await self._validate_media(product, media_keys, media_type)
        fingerprint = media_fingerprint([i.md5 or i.key for i in infos])
        model = await d.models.get(product_id)
        entitlement = await d.entitlements.for_seller(product.seller_id)
        decision = await self.cost.evaluate(
            principal=principal, product=product, model=model, kind=kind, media_fingerprint=fingerprint,
            image_count=len(media_keys) if media_type == "images" else d.settings.video_max_frames,
            entitlement=entitlement,
        )
        if decision.action == "join_active_job":
            return JobTicket(decision=decision, job=await d.jobs.get(decision.job_id))
        if decision.action == "reuse_existing":
            return JobTicket(decision=decision, version_id=decision.version_id)
        if decision.action == "clone_from":
            version = await self._clone(principal, product, model, decision, fingerprint, media_keys)
            return JobTicket(decision=decision, version_id=version.version_id)

        job = GenerationJob(
            product_id=product_id, seller_id=product.seller_id, kind=kind, plan=JOB_PLANS[kind],
            input=JobInput(media_keys=media_keys, media_type=media_type, language=language),
            cost_estimate_usd=decision.estimate_usd, idempotency_key=idempotency_key,
            quota_consumed=decision.quota_consumed,
            quota_period=d.period() if decision.quota_consumed else None,
        )
        job.artifacts["media_fingerprint"] = fingerprint
        job.artifacts["product_revision"] = product.revision
        await self._launch(principal, product, model, job)
        return JobTicket(decision=decision, job=job)

    # ── Seller: follow-up jobs on an existing version (improve/compress/export/regenerate) ──
    async def follow_up(
        self, principal: Principal, product_id: str, kind: JobKind, *, base_version_id: str | None = None,
        export_formats: list[str] | None = None,
    ) -> JobTicket:
        d = self.deps
        product = await owned_product(d, principal, product_id)
        model = await d.models.get(product_id)
        if model is None:
            raise NotFound("This product has no 3D model yet")
        if kind == JobKind.REGENERATE:
            if not model.source_media_keys:
                raise Conflict("Original photos are no longer available; upload new ones")
            media_type = "video" if len(model.source_media_keys) == 1 and model.source_media_keys[0].rsplit(
                ".", 1)[-1].lower() in ("mp4", "mov", "webm") else "images"
            return await self.create(principal, product_id, model.source_media_keys, media_type,
                                     kind=JobKind.REGENERATE)
        base_id = base_version_id or model.draft_version_id or model.published_version_id
        base = base_id and await d.versions.get(product_id, base_id)
        if not base:
            raise NotFound("Version not found")
        entitlement = await d.entitlements.for_seller(product.seller_id)
        decision = await self.cost.evaluate(principal=principal, product=product, model=model, kind=kind,
                                            media_fingerprint=None, image_count=0, entitlement=entitlement)
        if decision.action == "join_active_job":
            raise Conflict("A 3D job is already running for this product", details={"job_id": decision.job_id})
        job = GenerationJob(
            product_id=product_id, seller_id=product.seller_id, kind=kind, plan=JOB_PLANS[kind],
            input=JobInput(base_version_id=base.version_id, export_formats=export_formats or []),
            cost_estimate_usd=decision.estimate_usd, quota_consumed=decision.quota_consumed,
            quota_period=d.period() if decision.quota_consumed else None,
        )
        lod0 = base.asset(AssetKind.GLB, lod=0, rendered=True) or base.asset(AssetKind.GLB, rendered=False)
        if lod0 is None:
            raise Conflict("This version has no mesh to work from")
        job.artifacts["mesh"] = lod0.key
        await self._launch(principal, product, model, job)
        return JobTicket(decision=decision, job=job)

    async def get(self, principal: Principal, job_id: str) -> GenerationJob:
        job = await self.deps.jobs.get(job_id)
        if job is None:
            raise NotFound("Job not found")
        can_view_job(principal, job)
        return job

    async def cancel(self, principal: Principal, job_id: str) -> GenerationJob:
        d = self.deps
        job = await self.get(principal, job_id)
        if job.status.terminal:
            return job
        rev = job.revision
        job.status = JobStatus.CANCELLED
        job.finished_at = d.now()
        refund = take_refund(job)
        await d.jobs.save(job, rev)
        await apply_refund(d, job, refund)
        await self._release_model(job)
        await d.audit.record(principal.uid, "job.cancel", job.product_id, details={"job_id": job_id})
        metrics.JOBS.labels(job.kind.value, "cancelled").inc()
        return job

    async def retry(self, principal: Principal, job_id: str) -> JobTicket:
        """Resume a failed/cancelled job from the stage where it stopped (earlier stages are not
        re-run or re-paid). Jobs older than the work-file lifetime start over instead."""
        d = self.deps
        job = await self.get(principal, job_id)
        product = await owned_product(d, principal, job.product_id)
        if job.status not in (JobStatus.FAILED, JobStatus.CANCELLED):
            raise Conflict("Only failed or cancelled jobs can be retried")
        if job.error and job.error.code in NON_RESUMABLE:
            raise Conflict("This job can't be retried with the same photos; upload new ones",
                           details={"tips": job.artifacts.get("tips", [])})
        model = await d.models.get(job.product_id, job.part_id)
        if model and model.active_job_id and model.active_job_id != job.job_id:
            active = await d.jobs.get(model.active_job_id)
            if active and not active.status.terminal:
                raise Conflict("A 3D job is already running for this product", details={"job_id": active.job_id})
        if job.finished_at and d.now() - job.finished_at > timedelta(days=WORK_FILES_DAYS - 1):
            if job.kind == JobKind.SCAN:  # frames stay in the seller's scan folder: run the scan again
                return await self.launch_scan(principal, product, part_id=job.part_id,
                                              manifest_key=job.input.media_keys[0],
                                              scan_meta={k: job.artifacts[k] for k in SCAN_META if k in job.artifacts},
                                              frame_count=job.artifacts.get("frame_count", 120))
            if job.kind in (JobKind.GENERATE, JobKind.REGENERATE):
                return await self.create(principal, job.product_id, job.input.media_keys, job.input.media_type,
                                         kind=job.kind)
            return await self.follow_up(principal, job.product_id, job.kind,
                                        base_version_id=job.input.base_version_id,
                                        export_formats=job.input.export_formats)

        if await d.usage.spend(d.day()) >= d.settings.daily_budget_usd:
            raise BudgetExhausted("3D generation is busy right now; try again later",
                                  details={"retry_after_s": 3600})
        if job.kind in QUOTA_KINDS and not principal.is_admin and not job.quota_consumed:
            entitlement = await d.entitlements.for_seller(product.seller_id)
            if not await d.usage.try_consume(product.seller_id, d.period(), entitlement.monthly_generations):
                raise EntitlementRequired("You've used all your 3D generations for this month")
            job.quota_consumed, job.quota_period = True, d.period()
        stage = job.current_stage
        rev = job.revision
        job.status, job.error, job.finished_at, job.lease_until = JobStatus.QUEUED, None, None, None
        if stage is not None:
            job.attempts.pop(stage.value, None)
            job.artifacts.get("callbacks", {}).pop(stage.value, None)
        job.recompute_progress()
        try:
            await d.jobs.save(job, rev)
        except Conflict:
            await apply_refund(d, job, take_refund(job))
            raise
        if model is not None:
            for _ in range(3):
                model.active_job_id = job.job_id
                if model.status == ModelStatus.FAILED:
                    model.status = ModelStatus.GENERATING
                try:
                    await d.models.save(model, model.revision)
                    break
                except Conflict:
                    model = await d.models.get(job.product_id, job.part_id)
                    if model is None:
                        break
        try:
            await d.queue.publish(STAGE_POOL[stage], TaskMessage(job_id=job.job_id, stage=stage.value))
        except Exception as e:
            await self._abort(job, "queue_unavailable", "Could not queue the job; try again shortly")
            await self._release_model(job)
            raise Conflict("Could not queue the job; try again shortly") from e
        await d.audit.record(principal.uid, "job.retry", job.product_id,
                             details={"job_id": job.job_id, "stage": stage.value})
        return JobTicket(decision=CostDecision(action="proceed", reason=f"Resumed at {stage.value}"), job=job)

    async def delete_model(self, principal: Principal, product_id: str) -> None:
        """Delete the generated model, all versions, generated assets and the 3D uploads."""
        d = self.deps
        product = await owned_product(d, principal, product_id)
        for part in product.scan_parts:  # scanned parts other than "main" have their own model docs
            part_id = part.get("id")
            if part_id and part_id != MAIN_PART:
                await self._delete_part(principal, product_id, part_id)
        model = await d.models.get(product_id)
        if model is None:
            raise NotFound("This product has no 3D model")
        if model.active_job_id:
            active = await d.jobs.get(model.active_job_id)
            if active and not active.status.terminal:
                await self.cancel(principal, active.job_id)
        if model.published_url:  # buyers stop seeing it first; a seller's own GLB is left alone
            await d.catalog.clear_published_model(product_id, model.published_url)
        if product.scan_parts:  # scanned parts point at the assets deleted below
            await d.catalog.clear_scan_result(product_id)
        await d.models.delete(product_id)
        for version in await d.versions.list(product_id, limit=10_000):
            await d.versions.delete(product_id, version.version_id)
        removed = 0
        # Only what this service generated. Product photos belong to the product and stay.
        for blob in await d.storage.list(f"{d.settings.assets_prefix}/{product_id}/"):
            await d.storage.delete(blob.key)
            removed += 1
        await d.fingerprints.forget(product_id, model.media_fingerprint)
        await d.audit.record(principal.uid, "model.delete", product_id, details={"blobs_removed": removed})

    async def _delete_part(self, principal: Principal, product_id: str, part_id: str) -> None:
        d = self.deps
        model = await d.models.get(product_id, part_id)
        if model is None:
            return
        if model.active_job_id:
            active = await d.jobs.get(model.active_job_id)
            if active and not active.status.terminal:
                await self.cancel(principal, active.job_id)
        await d.models.delete(product_id, part_id)
        for version in await d.versions.list(product_id, limit=10_000, part_id=part_id):
            await d.versions.delete(product_id, version.version_id, part_id=part_id)

    # ── Seller: live scan (contract §3) ─────────────────────────────────
    async def launch_scan(self, principal: Principal, product: ProductRef, *, part_id: str, manifest_key: str,
                          scan_meta: dict, frame_count: int, idempotency_key: str | None = None) -> JobTicket:
        """Queue a JobKind.SCAN for one part. Same cost rules as generate: one running job per
        model (here: per part), per-scan cost ceiling, daily budget kill switch, monthly quota."""
        d = self.deps
        if idempotency_key:
            existing = await d.jobs.find_by_idempotency_key(product.seller_id, idempotency_key)
            if existing:
                return JobTicket(decision=CostDecision(action="join_active_job", reason="idempotent replay",
                                                       job_id=existing.job_id), job=existing)
        model = await d.models.get(product.product_id, part_id)
        entitlement = await d.entitlements.for_seller(product.seller_id)
        decision = await self.cost.evaluate(principal=principal, product=product, model=model, kind=JobKind.SCAN,
                                            media_fingerprint=None, image_count=frame_count,
                                            entitlement=entitlement)
        if decision.action == "join_active_job":
            raise Conflict("This part is already being built", details={"job_id": decision.job_id})
        job = GenerationJob(
            product_id=product.product_id, seller_id=product.seller_id, kind=JobKind.SCAN, part_id=part_id,
            plan=JOB_PLANS[JobKind.SCAN], input=JobInput(media_keys=[manifest_key], media_type="scan"),
            cost_estimate_usd=decision.estimate_usd, idempotency_key=idempotency_key,
            quota_consumed=decision.quota_consumed,
            quota_period=d.period() if decision.quota_consumed else None,
        )
        job.artifacts.update(scan_meta)
        job.artifacts["frame_count"] = frame_count
        job.artifacts["product_revision"] = product.revision
        await self._launch(principal, product, model, job)
        return JobTicket(decision=decision, job=job)

    # ── internals ───────────────────────────────────────────────────────
    async def _validate_media(self, product: ProductRef, keys: list[str], media_type: str):
        s = self.deps.settings
        if media_type == "images":
            if not s.min_images <= len(keys) <= s.max_images:
                raise InvalidInput(f"Add {s.min_images} to {s.max_images} photos of the product from different angles")
        elif media_type == "video":
            if len(keys) != 1:
                raise InvalidInput("Upload exactly one short video")
        else:
            raise InvalidInput("media_type must be 'images' or 'video'")
        if len(set(keys)) != len(keys):
            raise InvalidInput("Duplicate files in upload")
        prefix = s.media_prefix(product.seller_id, product.product_id)
        for k in keys:
            # Only the seller's own upload folder for this product; no traversal.
            if posixpath.normpath(k) != k or not k.startswith(prefix):
                raise InvalidInput("Photos must belong to this product")
        infos = await asyncio.gather(*(self.deps.storage.stat(k) for k in keys))
        for k, info in zip(keys, infos, strict=True):
            if info is None:
                raise InvalidInput(f"Upload not found: {posixpath.basename(k)}")
            if media_type == "images":
                if info.content_type not in IMAGE_TYPES_DECLARED or info.size > s.max_image_bytes:
                    raise InvalidInput(f"{posixpath.basename(k)} must be a JPEG/PNG/WebP under "
                                       f"{s.max_image_bytes // 2**20} MB")
            elif info.content_type not in VIDEO_TYPES_DECLARED or info.size > s.max_video_bytes:
                raise InvalidInput(f"Video must be MP4/MOV/WebM under {s.max_video_bytes // 2**20} MB")
        return infos

    async def _launch(self, principal: Principal, product: ProductRef, model: Model3D | None,
                      job: GenerationJob) -> None:
        d = self.deps
        if model is None:
            model = Model3D(product_id=product.product_id, seller_id=product.seller_id, part_id=job.part_id)
            expected = None
        else:
            expected = model.revision
        model.active_job_id = job.job_id
        if not model.published_version_id and not model.draft_version_id:
            model.status = ModelStatus.GENERATING
        await d.jobs.save(job, None)
        try:
            await d.models.save(model, expected)
        except Conflict:
            await self._abort(job, "conflict", "Another change happened at the same time; try again")
            raise
        try:
            first = job.current_stage
            await d.queue.publish(STAGE_POOL[first], TaskMessage(job_id=job.job_id, stage=first.value))
        except Exception as e:
            await self._abort(job, "queue_unavailable", "Could not queue the job; try again shortly")
            await self._release_model(job)
            raise Conflict("Could not queue the job; try again shortly") from e
        metrics.JOBS_CREATED.labels(job.kind.value).inc()
        await d.audit.record(principal.uid, f"job.create.{job.kind.value}", product.product_id,
                             details={"job_id": job.job_id, "estimate_usd": job.cost_estimate_usd})

    async def _abort(self, job: GenerationJob, code: str, message: str) -> None:
        from ..domain.models import JobError

        rev = job.revision
        job.status, job.error, job.finished_at = JobStatus.FAILED, JobError(code=code, message=message), \
            self.deps.now()
        refund = take_refund(job)
        await self.deps.jobs.save(job, rev)
        await apply_refund(self.deps, job, refund)

    async def _release_model(self, job: GenerationJob) -> None:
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

    async def _clone(self, principal: Principal, product: ProductRef, model: Model3D | None,
                     decision: CostDecision, fingerprint: str, media_keys: list[str]) -> ModelVersion:
        """Reuse assets the same seller already generated from identical media (zero AI cost)."""
        d = self.deps
        src = await d.versions.get(decision.source_product_id, decision.version_id)
        if src is None:
            raise NotFound("Source version disappeared")
        expected = model.revision if model else None
        model = model or Model3D(product_id=product.product_id, seller_id=product.seller_id)
        number = model.next_version_number()
        version = ModelVersion(
            product_id=product.product_id, number=number, source=VersionSource.GENERATION,
            base_assets=src.base_assets, quality=src.quality, analysis=src.analysis,
            edit_state=src.edit_state, created_by=principal.uid,
            note=f"Reused from your product {decision.source_product_id}",
        )
        await d.versions.save(version)
        model.draft_version_id = version.version_id
        model.status = ModelStatus.PUBLISHED if model.published_version_id else ModelStatus.DRAFT_READY
        model.media_fingerprint, model.product_revision = fingerprint, product.revision
        model.source_media_keys = media_keys
        await d.models.save(model, expected)
        await d.audit.record(principal.uid, "model.clone", product.product_id,
                             details={"from": decision.source_product_id})
        return version
