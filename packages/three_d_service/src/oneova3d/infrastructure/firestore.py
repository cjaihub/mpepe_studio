"""Cloud Firestore adapters.

Collections (prefix configurable, default `three_d_`):
  three_d_models/{modelId}                        Model3D aggregate; modelId = productId for part "main",
                                                  {productId}--{partId} for other scanned parts
  three_d_models/{modelId}/versions/{versionId}   ModelVersion
  three_d_scans/{scanId}                          live-scan capture sessions (contract §1)
  three_d_malware_scans/{sha256(key)}             objects that already passed the malware scan
  three_d_jobs/{jobId}                            GenerationJob (Flutter listens for progress)
  three_d_fingerprints/{sha256}                   exact media-set → product
  three_d_phash/{productId}                       perceptual hashes + LSH bands
  three_d_usage/{sellerId}_{yyyymm}               monthly generation counter
  three_d_spend/{yyyymmdd}                        platform-wide daily AI spend
  three_d_entitlements/{sellerId}                 per-seller plan overrides
  three_d_ratelimits/{bucket}_{window}            fixed-window counters (TTL on expireAt)
  three_d_audit/{autoId}                          append-only audit trail
"""

from __future__ import annotations

import hashlib
from datetime import UTC, datetime, timedelta
from typing import Any

from ..domain.errors import Conflict
from ..domain.models import (
    Entitlement,
    GenerationJob,
    Model3D,
    ModelVersion,
    ProductRef,
    ScanSession,
    model_doc_id,
)
from ..ports import (
    EntitlementPolicy,
    FingerprintRepository,
    JobRepository,
    ModelRepository,
    ProductCatalog,
    RateLimiter,
    ScanRecordRepository,
    ScanSessionRepository,
    UsageRepository,
    VersionRepository,
)


def _fs():
    from google.cloud import firestore

    return firestore


# The app's own model library (functions/src/models3d, model3dAttach) puts a tablet file,
# an AR file, the library model id and animation names next to model3dUrl. They describe
# the model being replaced, so every write of model3dUrl from this service clears them;
# otherwise tablets and "View in your room" would keep showing the old model.
LIBRARY_MODEL_FIELDS = ("model3dHdUrl", "model3dArUrl", "model3dId", "modelAnimations")


def without_library_model_fields() -> dict[str, Any]:
    fs = _fs()
    return {k: fs.DELETE_FIELD for k in LIBRARY_MODEL_FIELDS}


def _dump(model: Any) -> dict[str, Any]:
    return model.model_dump(mode="json")


class _Base:
    def __init__(self, db: Any, prefix: str):
        self.db, self.prefix = db, prefix

    def col(self, name: str):
        return self.db.collection(f"{self.prefix}{name}")


async def _save_with_revision(db: Any, ref: Any, entity: Any, expected_revision: int | None) -> None:
    fs = _fs()

    @fs.async_transactional
    async def tx_fn(tx):
        snap = await ref.get(transaction=tx)
        if expected_revision is None:
            if snap.exists:
                raise Conflict("Already exists")
        else:
            if not snap.exists or (snap.to_dict() or {}).get("revision") != expected_revision:
                raise Conflict("Modified by someone else; reload and try again")
        entity.revision = (expected_revision or 0) + 1
        entity.updated_at = datetime.now(UTC)
        tx.set(ref, _dump(entity))

    await tx_fn(db.transaction())


class FirestoreModelRepository(_Base, ModelRepository):
    async def get(self, product_id: str, part_id: str = "main") -> Model3D | None:
        snap = await self.col("models").document(model_doc_id(product_id, part_id)).get()
        return Model3D.model_validate(snap.to_dict()) if snap.exists else None

    async def save(self, model: Model3D, expected_revision: int | None) -> Model3D:
        await _save_with_revision(self.db, self.col("models").document(model.model_key), model, expected_revision)
        return model

    async def delete(self, product_id: str, part_id: str = "main") -> None:
        await self.col("models").document(model_doc_id(product_id, part_id)).delete()


class FirestoreVersionRepository(_Base, VersionRepository):
    def _vcol(self, product_id: str, part_id: str = "main"):
        return self.col("models").document(model_doc_id(product_id, part_id)).collection("versions")

    async def get(self, product_id: str, version_id: str, part_id: str = "main") -> ModelVersion | None:
        snap = await self._vcol(product_id, part_id).document(version_id).get()
        return ModelVersion.model_validate(snap.to_dict()) if snap.exists else None

    async def list(self, product_id: str, limit: int = 50, part_id: str = "main") -> list[ModelVersion]:
        fs = _fs()
        q = self._vcol(product_id, part_id).order_by("number", direction=fs.Query.DESCENDING).limit(limit)
        return [ModelVersion.model_validate(d.to_dict()) async for d in q.stream()]

    async def save(self, version: ModelVersion) -> None:
        await self._vcol(version.product_id, version.part_id).document(version.version_id).set(_dump(version))

    async def delete(self, product_id: str, version_id: str, part_id: str = "main") -> None:
        await self._vcol(product_id, part_id).document(version_id).delete()


class FirestoreScanSessions(_Base, ScanSessionRepository):
    async def get(self, scan_id: str) -> ScanSession | None:
        snap = await self.col("scans").document(scan_id).get()
        return ScanSession.model_validate(snap.to_dict()) if snap.exists else None

    async def save(self, scan: ScanSession, expected_revision: int | None) -> ScanSession:
        await _save_with_revision(self.db, self.col("scans").document(scan.scan_id), scan, expected_revision)
        return scan


class FirestoreJobRepository(_Base, JobRepository):
    async def get(self, job_id: str) -> GenerationJob | None:
        snap = await self.col("jobs").document(job_id).get()
        return GenerationJob.model_validate(snap.to_dict()) if snap.exists else None

    async def save(self, job: GenerationJob, expected_revision: int | None) -> GenerationJob:
        await _save_with_revision(self.db, self.col("jobs").document(job.job_id), job, expected_revision)
        return job

    async def find_by_idempotency_key(self, seller_id: str, key: str) -> GenerationJob | None:
        q = (self.col("jobs").where("seller_id", "==", seller_id).where("idempotency_key", "==", key).limit(1))
        async for d in q.stream():
            return GenerationJob.model_validate(d.to_dict())
        return None

    async def list(self, *, status=None, kind=None, seller_id=None, limit=50, before=None):
        fs = _fs()
        q = self.col("jobs")
        for field, value in (("status", status), ("kind", kind), ("seller_id", seller_id)):
            if value is not None:
                q = q.where(field, "==", str(value))
        if before is not None:
            q = q.where("created_at", "<", before.isoformat())
        q = q.order_by("created_at", direction=fs.Query.DESCENDING).limit(limit)
        return [GenerationJob.model_validate(d.to_dict()) async for d in q.stream()]


def _bands(h: int) -> list[str]:
    """4 × 16-bit LSH bands; any two hashes within Hamming distance 3 share a band."""
    return [f"{i}:{(h >> (16 * i)) & 0xFFFF:04x}" for i in range(4)]


class FirestoreFingerprintRepository(_Base, FingerprintRepository):
    async def find(self, fingerprint: str) -> tuple[str, str] | None:
        snap = await self.col("fingerprints").document(fingerprint).get()
        if not snap.exists:
            return None
        d = snap.to_dict()
        return d["product_id"], d["seller_id"]

    async def put(self, fingerprint: str, product_id: str, seller_id: str) -> None:
        await self.col("fingerprints").document(fingerprint).set({"product_id": product_id, "seller_id": seller_id})

    async def find_similar(self, perceptual_hashes: list[int], max_distance: int) -> list[tuple[str, str]]:
        probe = [b for h in perceptual_hashes[:7] for b in _bands(h)][:30]  # array_contains_any limit
        if not probe:
            return []
        hits: list[tuple[str, str]] = []
        q = self.col("phash").where("bands", "array_contains_any", probe).limit(50)
        async for d in q.stream():
            data = d.to_dict()
            other = [int(x, 16) for x in data.get("hashes", [])]
            matches = sum(1 for h in perceptual_hashes if any(bin(h ^ o).count("1") <= max_distance for o in other))
            if matches >= max(2, len(perceptual_hashes) // 2):
                hits.append((d.id, data["seller_id"]))
        return hits

    async def put_perceptual(self, product_id: str, seller_id: str, hashes: list[int]) -> None:
        await self.col("phash").document(product_id).set({
            "seller_id": seller_id,
            "hashes": [f"{h:016x}" for h in hashes],
            "bands": sorted({b for h in hashes for b in _bands(h)}),
        })

    async def forget(self, product_id: str, fingerprint: str | None) -> None:
        await self.col("phash").document(product_id).delete()
        if fingerprint:
            ref = self.col("fingerprints").document(fingerprint)
            snap = await ref.get()
            if snap.exists and (snap.to_dict() or {}).get("product_id") == product_id:
                await ref.delete()


class FirestoreUsageRepository(_Base, UsageRepository):
    async def try_consume(self, seller_id: str, period: str, limit: int) -> bool:
        fs = _fs()
        ref = self.col("usage").document(f"{seller_id}_{period}")

        @fs.async_transactional
        async def tx_fn(tx):
            snap = await ref.get(transaction=tx)
            count = (snap.to_dict() or {}).get("count", 0) if snap.exists else 0
            if count >= limit:
                return False
            tx.set(ref, {"seller_id": seller_id, "period": period, "count": count + 1}, merge=True)
            return True

        return await tx_fn(self.db.transaction())

    async def refund(self, seller_id: str, period: str) -> None:
        fs = _fs()
        await self.col("usage").document(f"{seller_id}_{period}").set({"count": fs.Increment(-1)}, merge=True)

    async def used(self, seller_id: str, period: str) -> int:
        snap = await self.col("usage").document(f"{seller_id}_{period}").get()
        return (snap.to_dict() or {}).get("count", 0) if snap.exists else 0

    async def add_spend(self, day: str, usd: float) -> float:
        fs = _fs()
        ref = self.col("spend").document(day)
        await ref.set({"usd": fs.Increment(usd)}, merge=True)
        snap = await ref.get()
        return float((snap.to_dict() or {}).get("usd", 0.0))

    async def spend(self, day: str) -> float:
        snap = await self.col("spend").document(day).get()
        return float((snap.to_dict() or {}).get("usd", 0.0)) if snap.exists else 0.0


class FirestoreScanRecords(_Base, ScanRecordRepository):
    """three_d_malware_scans/{sha256(key)} — keyed by object generation, so a re-uploaded file is always
    rescanned. (Moved from three_d_scans, which the live-scan contract now uses for capture sessions;
    old records simply expire — worst case a file is scanned once more.)"""

    def _ref(self, key: str):
        return self.col("malware_scans").document(hashlib.sha256(key.encode()).hexdigest())

    async def is_clean(self, key: str, generation: str) -> bool:
        snap = await self._ref(key).get()
        d = snap.to_dict() if snap.exists else {}
        return d.get("key") == key and d.get("generation") == generation

    async def mark_clean(self, key: str, generation: str) -> None:
        await self._ref(key).set({"key": key, "generation": generation,
                                  "expireAt": datetime.now(UTC) + timedelta(days=7)})


class FirestoreRateLimiter(_Base, RateLimiter):
    async def hit(self, bucket: str, limit: int, window_s: int) -> tuple[bool, int]:
        fs = _fs()
        now = datetime.now(UTC).timestamp()
        window = int(now // window_s)
        retry = int((window + 1) * window_s - now) + 1
        ref = self.col("ratelimits").document(f"{bucket.replace('/', '_')}_{window}")

        @fs.async_transactional
        async def tx_fn(tx):
            snap = await ref.get(transaction=tx)
            count = (snap.to_dict() or {}).get("count", 0) if snap.exists else 0
            if count >= limit:
                return False
            tx.set(ref, {"count": count + 1,
                         "expireAt": datetime.now(UTC) + timedelta(seconds=window_s * 2)}, merge=True)
            return True

        allowed = await tx_fn(self.db.transaction())
        return allowed, 0 if allowed else retry


def storage_path_from_url(url: str, bucket: str | None) -> str | None:
    """Firebase download URL (…/v0/b/<bucket>/o/<encoded path>?alt=media&token=…) → object path."""
    from urllib.parse import unquote, urlparse

    u = urlparse(url)
    if u.netloc != "firebasestorage.googleapis.com" or "/o/" not in u.path:
        return None
    b, _, enc = u.path.partition("/v0/b/")[2].partition("/o/")
    if bucket and b != bucket:
        return None
    return unquote(enc) or None


class FirestoreProductCatalog(ProductCatalog):
    """The 3D Shops catalog (products/{id}). Reads product data; writes only the model3d* fields."""

    OWNER_FALLBACKS = ("userId", "uid")

    def __init__(self, db: Any, collection: str, seller_field: str, bucket: str | None = None):
        self.db, self.collection, self.seller_field, self.bucket = db, collection, seller_field, bucket

    async def get(self, product_id: str) -> ProductRef | None:
        snap = await self.db.collection(self.collection).document(product_id).get()
        if not snap.exists:
            return None
        d = snap.to_dict() or {}
        owner = next((d.get(f) for f in (self.seller_field, *self.OWNER_FALLBACKS) if d.get(f)), "")
        urls = [u for u in [d.get("imageUrl"), *(d.get("imageUrls") or [])] if isinstance(u, str) and u]
        keys = list(dict.fromkeys(k for k in (storage_path_from_url(u, self.bucket) for u in urls) if k))
        revision = d.get("mediaRevision") or hashlib.sha256("|".join(urls).encode()).hexdigest()[:32]
        condition = d.get("condition") if isinstance(d.get("condition"), dict) else {}
        parts = [p for p in (d.get("scanParts") or []) if isinstance(p, dict)]
        return ProductRef(product_id=product_id, seller_id=str(owner), revision=str(revision),
                          title=str(d.get("name") or d.get("title") or ""), category=d.get("category") or None,
                          image_keys=keys, model3d_url=d.get("model3dUrl"), scan_parts=parts,
                          condition_grade=condition.get("grade") or None)

    async def set_published_model(self, product_id, glb_url, usdz_url, version_id) -> None:
        fs = _fs()
        await self.db.collection(self.collection).document(product_id).update({
            "model3dUrl": glb_url,
            "model3dIosUrl": usdz_url or fs.DELETE_FIELD,
            "model3dVersionId": version_id,
            "model3dSource": "oneova_ai",
            "updatedAt": fs.SERVER_TIMESTAMP,
            **without_library_model_fields(),
        })

    async def clear_published_model(self, product_id, only_if_url) -> None:
        fs = _fs()
        ref = self.db.collection(self.collection).document(product_id)

        @fs.async_transactional
        async def tx_fn(tx):
            snap = await ref.get(transaction=tx)
            if snap.exists and (snap.to_dict() or {}).get("model3dUrl") == only_if_url:
                tx.update(ref, {"model3dUrl": fs.DELETE_FIELD, "model3dIosUrl": fs.DELETE_FIELD,
                                "model3dVersionId": fs.DELETE_FIELD, "model3dSource": fs.DELETE_FIELD,
                                "updatedAt": fs.SERVER_TIMESTAMP, **without_library_model_fields()})

        await tx_fn(self.db.transaction())


    async def clear_scan_result(self, product_id) -> None:
        fs = _fs()
        ref = self.db.collection(self.collection).document(product_id)

        @fs.async_transactional
        async def tx_fn(tx):
            snap = await ref.get(transaction=tx)
            if not snap.exists:
                return
            d = snap.to_dict() or {}
            if not d.get("scanParts") and d.get("modelSource") != "scan":
                return
            update: dict[str, Any] = {
                "scanParts": fs.DELETE_FIELD,
                "defects": [x for x in d.get("defects") or [] if isinstance(x, dict)
                            and (x.get("source") != "ai" or x.get("confirmed"))],
                "updatedAt": fs.SERVER_TIMESTAMP,
            }
            if d.get("modelSource") == "scan":
                update["modelSource"] = fs.DELETE_FIELD
            tx.update(ref, update)

        await tx_fn(self.db.transaction())

    async def apply_scan_result(self, product_id, *, part, defects, version_id) -> None:
        from ..domain.scan import merge_defects, merge_scan_parts

        fs = _fs()
        ref = self.db.collection(self.collection).document(product_id)

        @fs.async_transactional
        async def tx_fn(tx):
            snap = await ref.get(transaction=tx)
            if not snap.exists:
                return
            d = snap.to_dict() or {}
            update: dict[str, Any] = {
                "scanParts": merge_scan_parts([p for p in d.get("scanParts") or [] if isinstance(p, dict)], part),
                "defects": merge_defects([x for x in d.get("defects") or [] if isinstance(x, dict)], defects,
                                         part["id"]),
                "modelSource": "scan",
                "updatedAt": fs.SERVER_TIMESTAMP,
            }
            if part["id"] == "main":
                update.update({"model3dUrl": part["glbUrl"], "model3dIosUrl": part.get("usdzUrl") or fs.DELETE_FIELD,
                               "model3dVersionId": version_id, "model3dSource": "oneova_ai",
                               **without_library_model_fields()})
            tx.update(ref, update)

        await tx_fn(self.db.transaction())


class FirestoreEntitlementPolicy(_Base, EntitlementPolicy):
    def __init__(self, db: Any, prefix: str, default_monthly: int, default_max_cost: float):
        super().__init__(db, prefix)
        self.default_monthly, self.default_max_cost = default_monthly, default_max_cost

    async def for_seller(self, seller_id: str) -> Entitlement:
        snap = await self.col("entitlements").document(seller_id).get()
        d = snap.to_dict() if snap.exists else {}
        return Entitlement(
            seller_id=seller_id,
            plan=d.get("plan", "free"),
            monthly_generations=int(d.get("monthlyGenerations", self.default_monthly)),
            max_cost_per_job_usd=float(d.get("maxCostPerJobUsd", self.default_max_cost)),
            max_cost_per_scan_usd=float(d.get("maxCostPerScanUsd", 2.0)),
            allow_usdz=bool(d.get("allowUsdz", True)),
        )
