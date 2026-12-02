"""In-memory adapters for local development and tests. Refused in staging/production."""

from __future__ import annotations

import asyncio
import hashlib
import time
from collections import defaultdict, deque
from datetime import UTC, datetime
from typing import Any

from ..domain.errors import Conflict, NotFound, Unauthenticated
from ..domain.models import (
    Entitlement,
    GenerationJob,
    Model3D,
    ModelVersion,
    Principal,
    ProductRef,
    Role,
    ScanSession,
    WorkerPool,
    model_doc_id,
)
from ..ports import (
    AuditLog,
    BlobInfo,
    BlobStorage,
    CdnSigner,
    EntitlementPolicy,
    FingerprintRepository,
    JobQueue,
    JobRepository,
    ModelRepository,
    Notifier,
    ProductCatalog,
    RateLimiter,
    ScanRecordRepository,
    ScanSessionRepository,
    TaskMessage,
    TokenVerifier,
    UsageRepository,
    VersionRepository,
)


class MemoryModelRepository(ModelRepository):
    def __init__(self) -> None:
        self.items: dict[str, Model3D] = {}

    async def get(self, product_id: str, part_id: str = "main") -> Model3D | None:
        m = self.items.get(model_doc_id(product_id, part_id))
        return m.model_copy(deep=True) if m else None

    async def save(self, model: Model3D, expected_revision: int | None) -> Model3D:
        current = self.items.get(model.model_key)
        if (current is None) != (expected_revision is None) or (current and current.revision != expected_revision):
            raise Conflict("Model was modified by someone else; reload and try again")
        model.revision = (expected_revision or 0) + 1
        model.updated_at = datetime.now(UTC)
        self.items[model.model_key] = model.model_copy(deep=True)
        return model

    async def delete(self, product_id: str, part_id: str = "main") -> None:
        self.items.pop(model_doc_id(product_id, part_id), None)


class MemoryVersionRepository(VersionRepository):
    def __init__(self) -> None:
        self.items: dict[tuple[str, str], ModelVersion] = {}  # (model doc id, version id)

    async def get(self, product_id: str, version_id: str, part_id: str = "main") -> ModelVersion | None:
        v = self.items.get((model_doc_id(product_id, part_id), version_id))
        return v.model_copy(deep=True) if v else None

    async def list(self, product_id: str, limit: int = 50, part_id: str = "main") -> list[ModelVersion]:
        key = model_doc_id(product_id, part_id)
        vs = [v for (p, _), v in self.items.items() if p == key]
        return [v.model_copy(deep=True) for v in sorted(vs, key=lambda v: v.number, reverse=True)[:limit]]

    async def save(self, version: ModelVersion) -> None:
        key = model_doc_id(version.product_id, version.part_id)
        self.items[(key, version.version_id)] = version.model_copy(deep=True)

    async def delete(self, product_id: str, version_id: str, part_id: str = "main") -> None:
        self.items.pop((model_doc_id(product_id, part_id), version_id), None)


class MemoryScanSessions(ScanSessionRepository):
    def __init__(self) -> None:
        self.items: dict[str, ScanSession] = {}

    async def get(self, scan_id: str) -> ScanSession | None:
        s = self.items.get(scan_id)
        return s.model_copy(deep=True) if s else None

    async def save(self, scan: ScanSession, expected_revision: int | None) -> ScanSession:
        current = self.items.get(scan.scan_id)
        if (current is None) != (expected_revision is None) or (current and current.revision != expected_revision):
            raise Conflict("Scan was modified concurrently")
        scan.revision = (expected_revision or 0) + 1
        scan.updated_at = datetime.now(UTC)
        self.items[scan.scan_id] = scan.model_copy(deep=True)
        return scan


class MemoryJobRepository(JobRepository):
    def __init__(self) -> None:
        self.items: dict[str, GenerationJob] = {}

    async def get(self, job_id: str) -> GenerationJob | None:
        j = self.items.get(job_id)
        return j.model_copy(deep=True) if j else None

    async def save(self, job: GenerationJob, expected_revision: int | None) -> GenerationJob:
        current = self.items.get(job.job_id)
        if (current is None) != (expected_revision is None) or (current and current.revision != expected_revision):
            raise Conflict("Job was modified concurrently")
        job.revision = (expected_revision or 0) + 1
        job.updated_at = datetime.now(UTC)
        self.items[job.job_id] = job.model_copy(deep=True)
        return job

    async def find_by_idempotency_key(self, seller_id: str, key: str) -> GenerationJob | None:
        for j in self.items.values():
            if j.seller_id == seller_id and j.idempotency_key == key:
                return j.model_copy(deep=True)
        return None

    async def list(self, *, status=None, kind=None, seller_id=None, limit=50, before=None):
        jobs = [
            j for j in self.items.values()
            if (status is None or j.status == status) and (kind is None or j.kind == kind)
            and (seller_id is None or j.seller_id == seller_id) and (before is None or j.created_at < before)
        ]
        jobs.sort(key=lambda j: j.created_at, reverse=True)
        return [j.model_copy(deep=True) for j in jobs[:limit]]


class MemoryFingerprintRepository(FingerprintRepository):
    def __init__(self) -> None:
        self.exact: dict[str, tuple[str, str]] = {}
        self.perceptual: dict[str, tuple[str, list[int]]] = {}

    async def find(self, fingerprint: str) -> tuple[str, str] | None:
        return self.exact.get(fingerprint)

    async def put(self, fingerprint: str, product_id: str, seller_id: str) -> None:
        self.exact[fingerprint] = (product_id, seller_id)

    async def find_similar(self, perceptual_hashes: list[int], max_distance: int) -> list[tuple[str, str]]:
        hits = []
        for pid, (sid, hashes) in self.perceptual.items():
            matches = sum(1 for h in perceptual_hashes if any(bin(h ^ o).count("1") <= max_distance for o in hashes))
            if perceptual_hashes and matches >= max(2, len(perceptual_hashes) // 2):
                hits.append((pid, sid))
        return hits

    async def put_perceptual(self, product_id: str, seller_id: str, hashes: list[int]) -> None:
        self.perceptual[product_id] = (seller_id, hashes)

    async def forget(self, product_id: str, fingerprint: str | None) -> None:
        self.perceptual.pop(product_id, None)
        if fingerprint and self.exact.get(fingerprint, ("",))[0] == product_id:
            self.exact.pop(fingerprint, None)


class MemoryUsageRepository(UsageRepository):
    def __init__(self) -> None:
        self.usage: dict[tuple[str, str], int] = defaultdict(int)
        self.daily: dict[str, float] = defaultdict(float)
        self._lock = asyncio.Lock()

    async def try_consume(self, seller_id: str, period: str, limit: int) -> bool:
        async with self._lock:
            if self.usage[(seller_id, period)] >= limit:
                return False
            self.usage[(seller_id, period)] += 1
            return True

    async def refund(self, seller_id: str, period: str) -> None:
        async with self._lock:
            self.usage[(seller_id, period)] = max(0, self.usage[(seller_id, period)] - 1)

    async def used(self, seller_id: str, period: str) -> int:
        return self.usage[(seller_id, period)]

    async def add_spend(self, day: str, usd: float) -> float:
        async with self._lock:
            self.daily[day] += usd
            return self.daily[day]

    async def spend(self, day: str) -> float:
        return self.daily[day]


class MemoryScanRecords(ScanRecordRepository):
    def __init__(self) -> None:
        self.clean: set[tuple[str, str]] = set()

    async def is_clean(self, key: str, generation: str) -> bool:
        return (key, generation) in self.clean

    async def mark_clean(self, key: str, generation: str) -> None:
        self.clean.add((key, generation))


class MemoryAuditLog(AuditLog):
    def __init__(self) -> None:
        self.entries: list[dict[str, Any]] = []

    async def record(self, actor, action, resource, outcome="ok", details=None) -> None:
        self.entries.append(
            {"actor": actor, "action": action, "resource": resource, "outcome": outcome, "details": details or {}}
        )


class MemoryBlobStorage(BlobStorage):
    def __init__(self) -> None:
        self.blobs: dict[str, tuple[bytes, str]] = {}
        self.generations: dict[str, int] = {}
        self._gen = 0

    async def put(self, key: str, data: bytes, content_type: str, *, immutable: bool = False) -> BlobInfo:
        self.blobs[key] = (bytes(data), content_type)
        self._gen += 1
        self.generations[key] = self._gen
        return BlobInfo(key, len(data), content_type, hashlib.md5(data).hexdigest(), str(self._gen))  # noqa: S324

    async def get(self, key: str) -> bytes:
        if key not in self.blobs:
            raise NotFound(f"Blob {key} not found")
        return self.blobs[key][0]

    async def stat(self, key: str) -> BlobInfo | None:
        if key not in self.blobs:
            return None
        data, ct = self.blobs[key]
        return BlobInfo(key, len(data), ct, hashlib.md5(data).hexdigest(), str(self.generations[key]))  # noqa: S324

    async def delete(self, key: str) -> None:
        self.blobs.pop(key, None)

    async def list(self, prefix: str) -> list[BlobInfo]:
        return [i for k in sorted(self.blobs) if k.startswith(prefix) and (i := await self.stat(k))]

    def uri(self, key: str) -> str:
        return f"memory://{key}"

    async def signed_url(self, key: str, ttl_s: int, *, method: str = "GET") -> str:
        return f"https://storage.local/{key}?expires={int(time.time()) + ttl_s}&method={method}"

    async def public_url(self, key: str) -> str:
        if key not in self.blobs:
            raise NotFound(f"Blob {key} not found")
        return f"https://storage.local/public/{key}?alt=media"


class MemoryCdnSigner(CdnSigner):
    def sign(self, key: str, ttl_s: int) -> str:
        return f"https://cdn.local/{key}?Expires={int(time.time()) + ttl_s}"


class MemoryQueue(JobQueue):
    def __init__(self) -> None:
        self.queues: dict[WorkerPool, deque[TaskMessage]] = {p: deque() for p in WorkerPool}

    async def publish(self, pool: WorkerPool, message: TaskMessage) -> None:
        self.queues[pool].append(message)

    async def depth(self, pool: WorkerPool) -> int | None:
        return len(self.queues[pool])

    def pop(self) -> tuple[WorkerPool, TaskMessage] | None:
        for pool, q in self.queues.items():
            if q:
                return pool, q.popleft()
        return None


class MemoryNotifier(Notifier):
    def __init__(self) -> None:
        self.sent: list[dict[str, Any]] = []

    async def notify(self, user_id: str, title: str, message: str, data: dict[str, str]) -> None:
        self.sent.append({"user_id": user_id, "title": title, "message": message, "data": data})


class MemoryProductCatalog(ProductCatalog):
    def __init__(self) -> None:
        self.products: dict[str, ProductRef] = {}
        self.models: dict[str, dict[str, Any]] = {}  # product_id -> model3d fields written
        self.scan_fields: dict[str, dict[str, Any]] = {}  # product_id -> defects / modelSource written

    async def get(self, product_id: str) -> ProductRef | None:
        p = self.products.get(product_id)
        if p is not None and product_id in self.models:
            p = p.model_copy(update={"model3d_url": self.models[product_id].get("model3dUrl")})
        return p

    async def set_published_model(self, product_id, glb_url, usdz_url, version_id) -> None:
        self.models[product_id] = {"model3dUrl": glb_url, "model3dIosUrl": usdz_url,
                                   "model3dVersionId": version_id, "model3dSource": "oneova_ai"}

    async def clear_published_model(self, product_id, only_if_url) -> None:
        if self.models.get(product_id, {}).get("model3dUrl") == only_if_url:
            self.models.pop(product_id)

    async def clear_scan_result(self, product_id) -> None:
        p = self.products.get(product_id)
        if p is not None:
            self.products[product_id] = p.model_copy(update={"scan_parts": []})
        fields = self.scan_fields.get(product_id)
        if fields is not None:
            fields["defects"] = [d for d in fields["defects"] if d.get("source") != "ai" or d.get("confirmed")]
            if fields.get("modelSource") == "scan":
                fields.pop("modelSource")

    async def apply_scan_result(self, product_id, *, part, defects, version_id) -> None:
        from ..domain.scan import merge_defects, merge_scan_parts

        p = self.products[product_id]
        fields = self.scan_fields.setdefault(product_id, {"defects": []})
        parts = merge_scan_parts(p.scan_parts, part)
        fields["defects"] = merge_defects(fields["defects"], defects, part["id"])
        fields["modelSource"] = "scan"
        self.products[product_id] = p.model_copy(update={"scan_parts": parts})
        if part["id"] == "main":
            await self.set_published_model(product_id, part["glbUrl"], part.get("usdzUrl"), version_id)


class StaticEntitlementPolicy(EntitlementPolicy):
    def __init__(self, monthly: int, max_cost: float, overrides: dict[str, Entitlement] | None = None):
        self.monthly, self.max_cost, self.overrides = monthly, max_cost, overrides or {}

    async def for_seller(self, seller_id: str) -> Entitlement:
        return self.overrides.get(seller_id) or Entitlement(
            seller_id=seller_id, monthly_generations=self.monthly, max_cost_per_job_usd=self.max_cost
        )


class StaticTokenVerifier(TokenVerifier):
    """Dev/test only: maps fixed bearer tokens to principals ("uid:role,role")."""

    def __init__(self, tokens: dict[str, str]):
        self.tokens = tokens

    async def verify(self, token: str) -> Principal:
        spec = self.tokens.get(token)
        if not spec:
            raise Unauthenticated("Invalid token")
        uid, _, roles = spec.partition(":")
        return Principal(uid=uid, roles=frozenset(Role(r) for r in (roles or "buyer").split(",")),
                         email_verified=True)


class MemoryRateLimiter(RateLimiter):
    """Sliding-window per process. Use the Firestore limiter when running several instances."""

    def __init__(self) -> None:
        self.hits: dict[str, deque[float]] = defaultdict(deque)

    async def hit(self, bucket: str, limit: int, window_s: int) -> tuple[bool, int]:
        now = time.monotonic()
        q = self.hits[bucket]
        while q and now - q[0] >= window_s:
            q.popleft()
        if len(q) >= limit:
            return False, max(1, int(window_s - (now - q[0])))
        q.append(now)
        return True, 0
