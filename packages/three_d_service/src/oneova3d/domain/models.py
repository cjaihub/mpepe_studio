"""Domain entities for the 3D Intelligence bounded context.

Entities are plain pydantic models so they serialize cleanly to Firestore and
to API responses, but they carry no infrastructure concerns.
"""

from __future__ import annotations

import enum
import uuid
from datetime import UTC, datetime
from typing import Any

from pydantic import BaseModel, ConfigDict, Field


def utcnow() -> datetime:
    return datetime.now(UTC)


def new_id(prefix: str) -> str:
    return f"{prefix}_{uuid.uuid4().hex[:24]}"


class Role(enum.StrEnum):
    BUYER = "buyer"
    SELLER = "seller"
    ADMIN = "admin"
    SERVICE = "service"


class Principal(BaseModel):
    """The authenticated caller."""

    model_config = ConfigDict(frozen=True)

    uid: str
    roles: frozenset[Role] = frozenset({Role.BUYER})
    email_verified: bool = False

    def has(self, role: Role) -> bool:
        return role in self.roles

    @property
    def is_admin(self) -> bool:
        return Role.ADMIN in self.roles


# ── Pipeline ──────────────────────────────────────────────────────────────────


class Stage(enum.StrEnum):
    INGEST = "ingest"
    ANALYZE = "analyze"
    GENERATE = "generate"
    REPAIR = "repair"
    TEXTURE = "texture"
    OPTIMIZE = "optimize"
    VALIDATE = "validate"
    EXPORT = "export"
    FINALIZE = "finalize"


class WorkerPool(enum.StrEnum):
    """Each pool is its own queue topic + Cloud Run worker so it scales on its own."""

    LIGHT = "light"  # IO-bound: ingest, analyze, validate, finalize
    HEAVY = "heavy"  # CPU/GPU-bound: generate, repair, texture, optimize, export


STAGE_POOL: dict[Stage, WorkerPool] = {
    Stage.INGEST: WorkerPool.LIGHT,
    Stage.ANALYZE: WorkerPool.LIGHT,
    Stage.GENERATE: WorkerPool.HEAVY,
    Stage.REPAIR: WorkerPool.HEAVY,
    Stage.TEXTURE: WorkerPool.HEAVY,
    Stage.OPTIMIZE: WorkerPool.HEAVY,
    Stage.VALIDATE: WorkerPool.LIGHT,
    Stage.EXPORT: WorkerPool.HEAVY,
    Stage.FINALIZE: WorkerPool.LIGHT,
}

# Stage weights drive the progress bar the seller sees.
STAGE_WEIGHT: dict[Stage, int] = {
    Stage.INGEST: 5,
    Stage.ANALYZE: 10,
    Stage.GENERATE: 40,
    Stage.REPAIR: 10,
    Stage.TEXTURE: 10,
    Stage.OPTIMIZE: 10,
    Stage.VALIDATE: 5,
    Stage.EXPORT: 5,
    Stage.FINALIZE: 5,
}


class JobKind(enum.StrEnum):
    GENERATE = "generate"
    REGENERATE = "regenerate"
    IMPROVE = "improve"
    COMPRESS = "compress"
    EXPORT = "export"


_FULL = [
    Stage.INGEST,
    Stage.ANALYZE,
    Stage.GENERATE,
    Stage.REPAIR,
    Stage.TEXTURE,
    Stage.OPTIMIZE,
    Stage.VALIDATE,
    Stage.EXPORT,
    Stage.FINALIZE,
]

JOB_PLANS: dict[JobKind, list[Stage]] = {
    JobKind.GENERATE: _FULL,
    JobKind.REGENERATE: _FULL,
    JobKind.IMPROVE: [Stage.REPAIR, Stage.TEXTURE, Stage.OPTIMIZE, Stage.VALIDATE, Stage.EXPORT, Stage.FINALIZE],
    JobKind.COMPRESS: [Stage.OPTIMIZE, Stage.VALIDATE, Stage.FINALIZE],
    JobKind.EXPORT: [Stage.EXPORT, Stage.FINALIZE],
}


class JobStatus(enum.StrEnum):
    QUEUED = "queued"
    RUNNING = "running"
    SUCCEEDED = "succeeded"
    FAILED = "failed"
    CANCELLED = "cancelled"

    @property
    def terminal(self) -> bool:
        return self in (JobStatus.SUCCEEDED, JobStatus.FAILED, JobStatus.CANCELLED)


class ProviderCall(BaseModel):
    stage: Stage
    capability: str
    provider_id: str
    ok: bool
    latency_ms: int
    cost_usd: float = 0.0
    error: str | None = None


class JobInput(BaseModel):
    media_keys: list[str] = Field(default_factory=list)
    media_type: str = "images"  # "images" | "video"
    base_version_id: str | None = None
    export_formats: list[str] = Field(default_factory=list)
    language: str = "en"


class JobError(BaseModel):
    code: str
    message: str
    retryable: bool = False


class GenerationJob(BaseModel):
    job_id: str = Field(default_factory=lambda: new_id("job"))
    product_id: str
    seller_id: str
    kind: JobKind
    status: JobStatus = JobStatus.QUEUED
    plan: list[Stage]
    stage_index: int = 0
    attempts: dict[str, int] = Field(default_factory=dict)
    progress: int = 0
    input: JobInput = Field(default_factory=JobInput)
    artifacts: dict[str, Any] = Field(default_factory=dict)
    skipped_stages: list[Stage] = Field(default_factory=list)
    cost_estimate_usd: float = 0.0
    cost_actual_usd: float = 0.0
    provider_calls: list[ProviderCall] = Field(default_factory=list)
    error: JobError | None = None
    result_version_id: str | None = None
    idempotency_key: str | None = None
    quota_consumed: bool = False
    quota_period: str | None = None  # yyyymm the quota was taken from (refunds go back there)
    lease_until: datetime | None = None
    revision: int = 0
    created_at: datetime = Field(default_factory=utcnow)
    updated_at: datetime = Field(default_factory=utcnow)
    started_at: datetime | None = None
    finished_at: datetime | None = None

    @property
    def current_stage(self) -> Stage | None:
        return self.plan[self.stage_index] if self.stage_index < len(self.plan) else None

    def recompute_progress(self) -> None:
        total = sum(STAGE_WEIGHT[s] for s in self.plan) or 1
        done = sum(STAGE_WEIGHT[s] for s in self.plan[: self.stage_index])
        self.progress = 100 if self.status == JobStatus.SUCCEEDED else min(99, round(100 * done / total))


# ── Models & versions ─────────────────────────────────────────────────────────


class AssetKind(enum.StrEnum):
    GLB = "glb"
    USDZ = "usdz"
    PREVIEW = "preview"
    THUMBNAIL = "thumbnail"


class AssetRef(BaseModel):
    model_config = ConfigDict(frozen=True)

    kind: AssetKind
    key: str  # content-addressed blob key — immutable, cache forever
    sha256: str
    size: int
    content_type: str
    lod: int | None = None  # 0 = full detail
    triangles: int | None = None


class Rgba(BaseModel):
    r: float = Field(ge=0, le=1)
    g: float = Field(ge=0, le=1)
    b: float = Field(ge=0, le=1)
    a: float = Field(default=1.0, ge=0, le=1)

    def as_list(self) -> list[float]:
        return [self.r, self.g, self.b, self.a]


class MaterialEdit(BaseModel):
    """Edits applied on top of a version's base mesh. `index` is the glTF material index."""

    index: int = Field(ge=0, le=255)
    base_color: Rgba | None = None
    metallic: float | None = Field(default=None, ge=0, le=1)
    roughness: float | None = Field(default=None, ge=0, le=1)
    emissive: tuple[float, float, float] | None = None
    base_color_texture_key: str | None = None
    double_sided: bool | None = None


class Lighting(BaseModel):
    preset: str = Field(default="studio", pattern=r"^(studio|neutral|outdoor|warm|night)$")
    exposure: float = Field(default=1.0, ge=0.1, le=4.0)
    shadow_intensity: float = Field(default=0.6, ge=0, le=1)
    environment_rotation_deg: float = Field(default=0, ge=-360, le=360)


class Camera(BaseModel):
    theta_deg: float = Field(default=30, ge=-360, le=360)
    phi_deg: float = Field(default=75, ge=0, le=180)
    radius_pct: float = Field(default=105, ge=10, le=500)
    target: tuple[float, float, float] | None = None
    fov_deg: float = Field(default=30, ge=10, le=90)


class EditState(BaseModel):
    materials: list[MaterialEdit] = Field(default_factory=list)
    lighting: Lighting = Field(default_factory=Lighting)
    camera: Camera = Field(default_factory=Camera)

    def material_map(self) -> dict[int, MaterialEdit]:
        return {m.index: m for m in self.materials}

    def merged_materials(self, edits: list[MaterialEdit]) -> list[MaterialEdit]:
        current = self.material_map()
        for e in edits:
            prev = current.get(e.index)
            if prev is None:
                current[e.index] = e
            else:
                data = prev.model_dump()
                data.update({k: v for k, v in e.model_dump().items() if v is not None})
                current[e.index] = MaterialEdit.model_validate(data)
        return [current[i] for i in sorted(current)]


class QualityCheck(BaseModel):
    name: str
    passed: bool
    value: float | str | None = None
    threshold: float | str | None = None
    message: str = ""
    blocking: bool = True


class QualityReport(BaseModel):
    score: float = Field(ge=0, le=1)
    passed: bool
    checks: list[QualityCheck] = Field(default_factory=list)
    ai_verdict: str | None = None
    tips: list[str] = Field(default_factory=list)


class VersionStatus(enum.StrEnum):
    DRAFT = "draft"
    PUBLISHED = "published"
    ARCHIVED = "archived"


class VersionSource(enum.StrEnum):
    GENERATION = "generation"
    REGENERATE = "regenerate"
    EDIT = "edit"
    AI_IMPROVE = "ai_improve"
    COMPRESS = "compress"
    REVERT = "revert"
    EXPORT = "export"


class ModelVersion(BaseModel):
    version_id: str = Field(default_factory=lambda: new_id("ver"))
    product_id: str
    number: int
    status: VersionStatus = VersionStatus.DRAFT
    source: VersionSource
    parent_version_id: str | None = None
    base_assets: list[AssetRef] = Field(default_factory=list)  # unedited mesh per LOD + extras
    rendered_assets: list[AssetRef] = Field(default_factory=list)  # base + edits applied (built on preview/publish)
    rendered_edit_hash: str | None = None
    edit_state: EditState = Field(default_factory=EditState)
    quality: QualityReport | None = None
    analysis: dict[str, Any] = Field(default_factory=dict)
    created_by: str
    created_at: datetime = Field(default_factory=utcnow)
    published_at: datetime | None = None
    note: str | None = None

    def asset(self, kind: AssetKind, lod: int | None = None, rendered: bool = True) -> AssetRef | None:
        pool = self.rendered_assets if rendered and self.rendered_assets else self.base_assets
        for a in pool:
            if a.kind == kind and (lod is None or a.lod == lod):
                return a
        return None


class ModelStatus(enum.StrEnum):
    GENERATING = "generating"
    DRAFT_READY = "draft_ready"
    PUBLISHED = "published"
    FAILED = "failed"


class Model3D(BaseModel):
    """Aggregate root: one per marketplace product."""

    product_id: str
    seller_id: str
    status: ModelStatus = ModelStatus.GENERATING
    draft_version_id: str | None = None
    published_version_id: str | None = None
    previous_published_version_id: str | None = None
    latest_version_number: int = 0
    source_media_keys: list[str] = Field(default_factory=list)
    media_fingerprint: str | None = None
    product_revision: str | None = None
    published_url: str | None = None  # the products/{id}.model3dUrl this service last wrote
    active_job_id: str | None = None
    revision: int = 0
    created_at: datetime = Field(default_factory=utcnow)
    updated_at: datetime = Field(default_factory=utcnow)

    def next_version_number(self) -> int:
        self.latest_version_number += 1
        return self.latest_version_number


class ProductRef(BaseModel):
    """What the 3D service needs to know about a marketplace product (read-only)."""

    product_id: str
    seller_id: str
    revision: str  # changes when the seller edits product media
    title: str = ""
    category: str | None = None
    image_keys: list[str] = Field(default_factory=list)  # storage paths of the product photos
    model3d_url: str | None = None


class Entitlement(BaseModel):
    seller_id: str
    plan: str = "free"
    monthly_generations: int
    max_cost_per_job_usd: float
    allow_usdz: bool = True
