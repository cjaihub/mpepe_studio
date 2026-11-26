"""Ports (interfaces) the application layer depends on.

Infrastructure adapters implement these; tests use the in-memory adapters.
Nothing here imports Google Cloud libraries.
"""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass
from datetime import datetime
from typing import Any

from .domain.models import (
    Entitlement,
    GenerationJob,
    Model3D,
    ModelVersion,
    Principal,
    ProductRef,
    ScanSession,
    WorkerPool,
)

# ── Persistence ───────────────────────────────────────────────────────────────


class ModelRepository(ABC):
    """Doc id = `{productId}` for part "main", `{productId}--{partId}` for other scanned parts."""

    @abstractmethod
    async def get(self, product_id: str, part_id: str = "main") -> Model3D | None: ...

    @abstractmethod
    async def save(self, model: Model3D, expected_revision: int | None) -> Model3D:
        """Persist (at model.model_key). Raises Conflict if the stored revision != expected_revision.

        `expected_revision=None` means "must not exist yet".
        """

    @abstractmethod
    async def delete(self, product_id: str, part_id: str = "main") -> None: ...


class VersionRepository(ABC):
    @abstractmethod
    async def get(self, product_id: str, version_id: str, part_id: str = "main") -> ModelVersion | None: ...

    @abstractmethod
    async def list(self, product_id: str, limit: int = 50, part_id: str = "main") -> list[ModelVersion]: ...

    @abstractmethod
    async def save(self, version: ModelVersion) -> None: ...

    @abstractmethod
    async def delete(self, product_id: str, version_id: str, part_id: str = "main") -> None: ...


class ScanSessionRepository(ABC):
    """three_d_scans/{scanId}: one live-scan capture (server-only collection)."""

    @abstractmethod
    async def get(self, scan_id: str) -> ScanSession | None: ...

    @abstractmethod
    async def save(self, scan: ScanSession, expected_revision: int | None) -> ScanSession: ...


class JobRepository(ABC):
    @abstractmethod
    async def get(self, job_id: str) -> GenerationJob | None: ...

    @abstractmethod
    async def save(self, job: GenerationJob, expected_revision: int | None) -> GenerationJob: ...

    @abstractmethod
    async def find_by_idempotency_key(self, seller_id: str, key: str) -> GenerationJob | None: ...

    @abstractmethod
    async def list(
        self, *, status: str | None = None, kind: str | None = None, seller_id: str | None = None,
        limit: int = 50, before: datetime | None = None,
    ) -> list[GenerationJob]:
        """Newest first. `before` pages by created_at."""


class FingerprintRepository(ABC):
    """Maps a media fingerprint to the product whose model was built from it."""

    @abstractmethod
    async def find(self, fingerprint: str) -> tuple[str, str] | None:
        """Return (product_id, seller_id) or None."""

    @abstractmethod
    async def put(self, fingerprint: str, product_id: str, seller_id: str) -> None: ...

    @abstractmethod
    async def find_similar(self, perceptual_hashes: list[int], max_distance: int) -> list[tuple[str, str]]: ...

    @abstractmethod
    async def put_perceptual(self, product_id: str, seller_id: str, hashes: list[int]) -> None: ...

    @abstractmethod
    async def forget(self, product_id: str, fingerprint: str | None) -> None:
        """Remove a product's exact and perceptual fingerprints (model deleted)."""


class UsageRepository(ABC):
    @abstractmethod
    async def try_consume(self, seller_id: str, period: str, limit: int) -> bool:
        """Atomically increment usage if below limit. Returns False when the quota is used up."""

    @abstractmethod
    async def refund(self, seller_id: str, period: str) -> None: ...

    @abstractmethod
    async def used(self, seller_id: str, period: str) -> int: ...

    @abstractmethod
    async def add_spend(self, day: str, usd: float) -> float:
        """Add to the platform-wide daily spend and return the new total."""

    @abstractmethod
    async def spend(self, day: str) -> float: ...


class ScanRecordRepository(ABC):
    """Remembers which exact object generations already passed the malware scan."""

    @abstractmethod
    async def is_clean(self, key: str, generation: str) -> bool: ...

    @abstractmethod
    async def mark_clean(self, key: str, generation: str) -> None: ...


class AuditLog(ABC):
    @abstractmethod
    async def record(
        self,
        actor: str,
        action: str,
        resource: str,
        outcome: str = "ok",
        details: dict[str, Any] | None = None,
    ) -> None: ...


# ── Storage & delivery ────────────────────────────────────────────────────────


@dataclass(frozen=True)
class BlobInfo:
    key: str
    size: int
    content_type: str
    md5: str | None = None
    generation: str | None = None  # changes whenever the object is re-created


class BlobStorage(ABC):
    @abstractmethod
    async def put(self, key: str, data: bytes, content_type: str, *, immutable: bool = False) -> BlobInfo: ...

    @abstractmethod
    async def get(self, key: str) -> bytes: ...

    @abstractmethod
    async def stat(self, key: str) -> BlobInfo | None: ...

    @abstractmethod
    async def delete(self, key: str) -> None: ...

    @abstractmethod
    async def list(self, prefix: str) -> list[BlobInfo]: ...

    @abstractmethod
    def uri(self, key: str) -> str:
        """A URI that self-hosted model servers in the same project can read (gs://…)."""

    @abstractmethod
    async def signed_url(self, key: str, ttl_s: int, *, method: str = "GET") -> str:
        """Short-lived URL for private objects (drafts, originals)."""

    @abstractmethod
    async def public_url(self, key: str) -> str:
        """Stable download URL (Firebase Storage token URL), the same kind 3D Shops stores today."""


class CdnSigner(ABC):
    @abstractmethod
    def sign(self, key: str, ttl_s: int) -> str:
        """Signed CDN URL for published, immutable assets."""


# ── Messaging ─────────────────────────────────────────────────────────────────


@dataclass(frozen=True)
class TaskMessage:
    job_id: str
    stage: str
    attempt: int = 1


class JobQueue(ABC):
    @abstractmethod
    async def publish(self, pool: WorkerPool, message: TaskMessage) -> None: ...

    async def depth(self, pool: WorkerPool) -> int | None:  # optional
        return None


class Notifier(ABC):
    @abstractmethod
    async def notify(self, user_id: str, title: str, message: str, data: dict[str, str]) -> None: ...


# ── Integrations with existing Oneova modules (read-only) ────────────────────


class ProductCatalog(ABC):
    """The existing 3D Shops catalog (products/{id})."""

    @abstractmethod
    async def get(self, product_id: str) -> ProductRef | None: ...

    @abstractmethod
    async def set_published_model(self, product_id: str, glb_url: str, usdz_url: str | None,
                                  version_id: str) -> None:
        """Point the product at the published model (model3dUrl / model3dIosUrl) so the
        existing Product3DViewer, feed and AR show it without any app change."""

    @abstractmethod
    async def clear_published_model(self, product_id: str, only_if_url: str) -> None:
        """Remove model3dUrl only if it is still the one this service wrote (never a seller's own GLB)."""

    async def apply_scan_result(self, product_id: str, *, part: dict[str, Any], defects: list[dict[str, Any]],
                                version_id: str) -> None:
        """Atomically: upsert `scanParts[part.id]`, replace that part's unconfirmed AI defects,
        set `modelSource: "scan"`; for part "main" also mirror glbUrl/usdzUrl to model3dUrl /
        model3dIosUrl so older app builds keep showing a model. Server-only fields (contract §1)."""
        raise NotImplementedError

    async def clear_scan_result(self, product_id: str) -> None:
        """Model deleted: drop scanParts / modelSource (unless "library") and the AI's unconfirmed
        defects, whose pins pointed at the deleted mesh. Seller and confirmed defects stay."""
        raise NotImplementedError


# ── 3D library (workstream F owns application/library.py) ────────────────────


@dataclass(frozen=True)
class ScanFinalized:
    """Facts finalize hands to the library after a scan part is published."""

    product_id: str
    seller_id: str
    part_id: str
    part_kind: str
    version_id: str
    quality_passed: bool
    quality_score: float
    condition_grade: str | None
    part: dict[str, Any]  # the scanParts entry that was written
    title: str = ""
    category: str | None = None
    keyframe_keys: tuple[str, ...] = ()  # a few sharp frames, for the SigLIP embedding


class ScanLibrary(ABC):
    @abstractmethod
    async def on_scan_finalized(self, event: ScanFinalized) -> str | None:
        """Add/update a three_d_library entry when the entry rule allows it (consents.shareScans,
        condition new/unset, quality passed). Returns the library asset id, if any."""


class NoopScanLibrary(ScanLibrary):
    async def on_scan_finalized(self, event: ScanFinalized) -> str | None:
        return None


class EntitlementPolicy(ABC):
    @abstractmethod
    async def for_seller(self, seller_id: str) -> Entitlement: ...


# ── Security ──────────────────────────────────────────────────────────────────


class TokenVerifier(ABC):
    @abstractmethod
    async def verify(self, token: str) -> Principal: ...


@dataclass(frozen=True)
class ScanResult:
    clean: bool
    signature: str | None = None


class MalwareScanner(ABC):
    @abstractmethod
    async def scan(self, data: bytes) -> ScanResult: ...


class RateLimiter(ABC):
    @abstractmethod
    async def hit(self, bucket: str, limit: int, window_s: int) -> tuple[bool, int]:
        """Record one hit. Returns (allowed, retry_after_seconds)."""


class FrameExtractor(ABC):
    """Turns a short product video into still frames for reconstruction."""

    @abstractmethod
    async def extract(self, video: bytes, max_frames: int) -> list[bytes]: ...


class Clock(ABC):
    @abstractmethod
    def now(self) -> datetime: ...
