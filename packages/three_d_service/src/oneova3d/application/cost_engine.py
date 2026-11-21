"""Smart Cost Engine — decides whether an AI job should run at all.

Order of checks (cheapest first, no AI is called here):
  1. a job for this product is already running      → join it
  2. a valid model already exists for the same media → reuse it
  3. the same seller already has a model built from identical media → clone it
  4. estimated cost within the seller's per-job ceiling (live scans: per-scan ceiling)
  5. platform daily budget not exhausted (kill switch; also re-checked before every GPU scan stage)
  6. seller still has monthly generations left       → consume one
"""

from __future__ import annotations

from typing import Literal

from pydantic import BaseModel

from ..ai_router import Capability, RoutingPolicy
from ..domain.errors import BudgetExhausted, EntitlementRequired
from ..domain.models import GPU_SCAN_STAGES, JOB_PLANS, Entitlement, JobKind, Model3D, Principal, ProductRef, Stage
from ..observability import metrics
from .deps import Deps

STAGE_CAPABILITIES: dict[Stage, list[Capability]] = {
    Stage.ANALYZE: [Capability.IMAGE_ANALYSIS, Capability.CONTENT_MODERATION],
    Stage.GENERATE: [Capability.IMAGE_TO_3D],
    Stage.REPAIR: [Capability.MESH_REPAIR],
    Stage.TEXTURE: [Capability.TEXTURE_ENHANCEMENT],
    Stage.OPTIMIZE: [Capability.MESH_OPTIMIZATION],
    Stage.VALIDATE: [Capability.PREVIEW_RENDER, Capability.QUALITY_VERIFICATION],
    Stage.EXPORT: [Capability.FORMAT_CONVERSION],
    # Live scan: GPU stages are priced by the self-hosted providers' typical GPU seconds.
    Stage.SCAN_INGEST: [Capability.CONTENT_MODERATION],
    Stage.SCAN_MASKS: [Capability.SCAN_MASKS],
    Stage.SCAN_POSES: [Capability.SCAN_RECONSTRUCT],
    Stage.SCAN_SPLAT: [Capability.SCAN_RECONSTRUCT],
    Stage.SCAN_MESH: [Capability.SCAN_MESH],
    Stage.SCAN_TEXTURE: [Capability.SCAN_MESH],
    Stage.SCAN_DEFECTS: [Capability.DEFECT_DETECTION, Capability.PROJECT_POINTS],
    Stage.SCAN_FILL: [Capability.SCAN_MESH],
}

# Vision calls see a sample of frames, not the whole scan (see the scan stages); GPU calls are
# priced by their typical GPU seconds, whatever the frame count.
SCAN_SAMPLED_UNITS = {(Stage.SCAN_INGEST, Capability.CONTENT_MODERATION): 12,
                      (Stage.SCAN_DEFECTS, Capability.DEFECT_DETECTION): 12}

# Kinds that use GPU generation and therefore count against the monthly quota.
QUOTA_KINDS = {JobKind.GENERATE, JobKind.REGENERATE, JobKind.IMPROVE, JobKind.SCAN}


class CostDecision(BaseModel):
    action: Literal["proceed", "join_active_job", "reuse_existing", "clone_from"]
    reason: str
    estimate_usd: float = 0.0
    job_id: str | None = None
    version_id: str | None = None
    source_product_id: str | None = None
    quota_consumed: bool = False


class SmartCostEngine:
    def __init__(self, deps: Deps):
        self.deps = deps

    def estimate(self, kind: JobKind, image_count: int = 8) -> float:
        total = 0.0
        policy = RoutingPolicy(strategy="balanced")
        for stage in JOB_PLANS[kind]:
            for cap in STAGE_CAPABILITIES.get(stage, []):
                if (stage, cap) in SCAN_SAMPLED_UNITS:
                    units: float | None = min(image_count, SCAN_SAMPLED_UNITS[(stage, cap)])
                elif stage in GPU_SCAN_STAGES or stage == Stage.SCAN_DEFECTS:
                    units = None
                else:
                    units = image_count if stage in (Stage.ANALYZE, Stage.GENERATE) else None
                total += self.deps.router.estimate(cap, policy, units)
        return round(total, 4)

    async def evaluate(
        self,
        *,
        principal: Principal,
        product: ProductRef,
        model: Model3D | None,
        kind: JobKind,
        media_fingerprint: str | None,
        image_count: int,
        entitlement: Entitlement,
    ) -> CostDecision:
        d = self.deps
        if model and model.active_job_id:
            job = await d.jobs.get(model.active_job_id)
            if job and not job.status.terminal:
                return self._out(CostDecision(action="join_active_job", reason="A 3D job is already running",
                                              job_id=job.job_id))

        if kind == JobKind.GENERATE and model and media_fingerprint:
            current = model.published_version_id or model.draft_version_id
            if (current and model.media_fingerprint == media_fingerprint
                    and model.product_revision == product.revision):
                return self._out(CostDecision(action="reuse_existing", version_id=current,
                                              reason="A 3D model for these exact photos already exists"))

        if kind in (JobKind.GENERATE, JobKind.REGENERATE) and media_fingerprint:
            hit = await d.fingerprints.find(media_fingerprint)
            if hit and hit[0] != product.product_id:
                src_pid, src_seller = hit
                if src_seller == product.seller_id:
                    src = await d.models.get(src_pid)
                    src_version = src and (src.published_version_id or src.draft_version_id)
                    if src_version:
                        return self._out(CostDecision(
                            action="clone_from", source_product_id=src_pid, version_id=src_version,
                            reason="You already have a 3D model made from identical photos"))
                else:
                    await d.audit.record(principal.uid, "duplicate_media_other_seller", product.product_id,
                                         "flagged", {"other_product": src_pid})

        estimate = self.estimate(kind, image_count)
        ceiling = entitlement.max_cost_per_scan_usd if kind == JobKind.SCAN else entitlement.max_cost_per_job_usd
        if estimate > ceiling and not principal.is_admin:
            raise EntitlementRequired(
                "This job exceeds your plan's per-model limit",
                details={"estimate_usd": estimate, "limit_usd": ceiling},
            )
        spent = await d.usage.spend(d.day())
        if spent + estimate > d.settings.daily_budget_usd:
            metrics.COST_DECISIONS.labels("budget_exhausted").inc()
            raise BudgetExhausted("3D generation is busy right now; your request can be retried later",
                                  details={"retry_after_s": 3600})
        consumed = False
        if kind in QUOTA_KINDS and not principal.is_admin:
            if not await d.usage.try_consume(product.seller_id, d.period(), entitlement.monthly_generations):
                metrics.COST_DECISIONS.labels("quota_exhausted").inc()
                raise EntitlementRequired(
                    "You've used all your 3D generations for this month",
                    details={"plan": entitlement.plan, "monthly_generations": entitlement.monthly_generations},
                )
            consumed = True
        return self._out(CostDecision(action="proceed", reason="ok", estimate_usd=estimate, quota_consumed=consumed))

    @staticmethod
    def _out(decision: CostDecision) -> CostDecision:
        metrics.COST_DECISIONS.labels(decision.action).inc()
        return decision
