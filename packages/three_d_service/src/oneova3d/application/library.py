"""Oneova 3D library: keep every good scan of a new item and offer it to the next seller.

Spec: `docs/shops3d/live-scan/contract.md` section 5.

* **Entry** (`record_scan`, called by the scan pipeline's `finalize` stage): a scan joins the
  shared library only when the seller turned on `consents.shareScans`, the product is new (or
  its condition is unset) and the model passed quality. The original seller stays the owner.
  Its files (GLB, USDZ, splat, poster) are **copied into library-owned storage**
  (`library/{asset_id}/…`), so the entry keeps working after the seller deletes the model,
  the product or their account. Products that reuse it point at those copies too.
* **Match** (`match`): GTIN exact match first, then Firestore vector search on a 768-d SigLIP
  image embedding (cosine ≥ 0.82), optionally re-ranked with a text embedding; top 5.
* **Use** (`use`): copies the asset's published parts into the product's `scanParts`, sets
  `modelSource: "library"` and `libraryAssetId`, counts the use. No GPU work. Refused for used
  items: wear is unique, so used items must be scanned.

Ports defined here: `LibraryStore` (three_d_library docs), `LibraryProducts` (products/{id} and
biz_shops/{uid}.consents), `LibraryFiles` (library-owned file copies) and `Embedder` (SigLIP).
Google Cloud adapters live in `infrastructure/library_gcp.py`; in-memory fakes for tests and local dev are at the bottom.
"""

from __future__ import annotations

import abc
import hashlib
import logging
import math
import os
import re
from dataclasses import dataclass, field, replace
from datetime import UTC, datetime
from typing import Any

from ..domain.errors import Conflict, InvalidInput, NotFound, PermissionDenied
from ..domain.models import Principal

log = logging.getLogger("oneova3d.library")

EMBEDDING_DIM = 768
MATCH_MIN_COSINE = 0.82
MATCH_LIMIT = 5
TEXT_WEIGHT = 0.15  # re-rank: final = (1 - w) * image cosine + w * text cosine
MAX_EMBED_IMAGES = 4
NEW = "new"
LIBRARY_PREFIX = "library/"  # library-owned files; model/product/account deletes must never touch it
FILE_FIELDS = ("glbUrl", "usdzUrl", "splatUrl", "posterUrl")
MAX_FILE_BYTES = 400 * 1024 * 1024

_GTIN = re.compile(r"^\d{8,14}$")


def library_asset_id(product_id: str) -> str:
    """One library entry per source product, so repeated finalizes update instead of duplicating."""
    return "lib_" + hashlib.sha256(f"library:{product_id}".encode()).hexdigest()[:24]


def normalize(v: list[float]) -> list[float]:
    n = math.sqrt(sum(x * x for x in v))
    return [x / n for x in v] if n > 0 else list(v)


def mean_vector(vectors: list[list[float]]) -> list[float] | None:
    if not vectors:
        return None
    dim = len(vectors[0])
    acc = [0.0] * dim
    for v in vectors:
        for i, x in enumerate(normalize(v)):
            acc[i] += x
    return normalize(acc)


def cosine(a: list[float], b: list[float]) -> float:
    return sum(x * y for x, y in zip(normalize(a), normalize(b), strict=True))


def is_new(grade: str | None) -> bool:
    """Condition unset counts as new (contract §1: new goods may omit it)."""
    return grade in (None, "", NEW)


# ── Data ──────────────────────────────────────────────────────────────────────


@dataclass
class LibraryEntry:
    """`three_d_library/{asset_id}` (server-only)."""

    asset_id: str
    owner_shop_id: str
    source_product_id: str
    title: str = ""
    brand: str | None = None
    model: str | None = None
    category: str | None = None
    gtin: str | None = None
    part_kinds: list[str] = field(default_factory=list)
    condition_class: str = NEW
    share_ok: bool = True
    quality_score: float = 0.0
    uses_count: int = 0
    embedding: list[float] | None = None       # SigLIP image, 768-d, L2-normalized
    text_embedding: list[float] | None = None  # same model's text tower
    embedding_model: str | None = None         # vectors from different models are not comparable
    source_versions: dict[str, str] = field(default_factory=dict)
    # Published ScanPart maps (contract §1) without libraryAssetId; `use` copies them.
    parts: list[dict[str, Any]] = field(default_factory=list)  # URLs point at library-owned copies
    file_sources: dict[str, str] = field(default_factory=dict)  # sha256(source URL)[:24] → library copy URL
    created_at: datetime | None = None
    updated_at: datetime | None = None

    @property
    def poster_url(self) -> str:
        for p in self.parts:
            if p.get("id") == "main" and p.get("posterUrl"):
                return str(p["posterUrl"])
        return next((str(p["posterUrl"]) for p in self.parts if p.get("posterUrl")), "")


@dataclass
class ProductInfo:
    """What the library needs from `products/{id}`."""

    product_id: str
    seller_id: str
    title: str = ""
    brand: str | None = None
    model: str | None = None
    category: str | None = None
    gtin: str | None = None
    condition_grade: str | None = None
    image_keys: list[str] = field(default_factory=list)  # storage paths of the product photos
    model_source: str | None = None
    library_asset_id: str | None = None


@dataclass(frozen=True)
class LibraryDecision:
    """Result of `record_scan`. `reason` is set when nothing was added."""

    added: bool
    asset_id: str | None = None
    created: bool = False
    reason: str | None = None


@dataclass(frozen=True)
class LibraryMatch:
    entry: LibraryEntry
    score: float      # image cosine (1.0 for a GTIN match); what the 0.82 threshold applies to
    matched_by: str   # gtin | image
    rank: float = 0.0  # ordering key: score re-ranked with the text embedding

    def to_json(self, caller_uid: str | None = None) -> dict[str, Any]:
        e = self.entry
        return {
            "assetId": e.asset_id, "title": e.title, "brand": e.brand, "model": e.model,
            "category": e.category, "posterUrl": e.poster_url, "score": round(self.score, 4),
            "matchedBy": self.matched_by, "parts": list(e.part_kinds), "usesCount": e.uses_count,
            "ownedByYou": caller_uid is not None and caller_uid == e.owner_shop_id,
        }


# ── Ports ─────────────────────────────────────────────────────────────────────


class LibraryStore(abc.ABC):
    """`three_d_library` collection. Searches only return shareable entries of new items."""

    @abc.abstractmethod
    async def get(self, asset_id: str) -> LibraryEntry | None: ...

    @abc.abstractmethod
    async def save(self, entry: LibraryEntry) -> None: ...

    @abc.abstractmethod
    async def find_by_gtin(self, gtin: str, limit: int) -> list[LibraryEntry]:
        """share_ok and condition_class == new only."""

    @abc.abstractmethod
    async def nearest(self, embedding: list[float], limit: int, min_cosine: float) -> list[tuple[LibraryEntry, float]]:
        """Vector search on `embedding` (COSINE); returns (entry, cosine similarity), best first,
        share_ok and condition_class == new only."""

    @abc.abstractmethod
    async def increment_uses(self, asset_id: str) -> None: ...


class LibraryProducts(abc.ABC):
    """`products/{id}` and `biz_shops/{uid}.consents`."""

    @abc.abstractmethod
    async def get(self, product_id: str) -> ProductInfo | None: ...

    @abc.abstractmethod
    async def share_scans(self, seller_id: str) -> bool:
        """`biz_shops/{seller_id}.consents.shareScans == true`."""

    @abc.abstractmethod
    async def apply_library_model(self, product_id: str, asset_id: str, parts: list[dict[str, Any]]) -> bool:
        """Write `scanParts`, `modelSource: "library"`, `libraryAssetId` and the main part's
        `model3dUrl` / `model3dIosUrl`. Must re-check, atomically, that the condition is still new.
        Returns False (and writes nothing) when the product already uses this asset."""

    @abc.abstractmethod
    async def read_image(self, key: str) -> bytes: ...


class LibraryFiles(abc.ABC):
    """Copies a published file into library-owned storage and returns its stable URL."""

    @abc.abstractmethod
    async def copy(self, url: str, dest_key: str) -> str: ...


class Embedder(abc.ABC):
    """SigLIP image + text embeddings (768-d, one shared space).

    Adapters: Vertex AI endpoint serving SigLIP now, the self-hosted SigLIP server on our own
    Cloud Run GPU later (`infrastructure/library_gcp.py`). Keep the same model in both so stored
    vectors stay comparable (`model_id` is saved on every entry)."""

    model_id: str = "siglip"

    @abc.abstractmethod
    async def embed_images(self, images: list[bytes]) -> list[list[float]]: ...

    @abc.abstractmethod
    async def embed_texts(self, texts: list[str]) -> list[list[float]]: ...


# ── Service ───────────────────────────────────────────────────────────────────


class LibraryService:
    """3D library use cases. Workstream B calls `record_scan` from `finalize`:

        decision = await library.record_scan(
            product_id: str,                       # products/{id}
            parts: list[dict],                     # the published ScanPart maps just written
            quality_passed: bool,                  # quality.passed of this scan
            quality_score: float = 0.0,            # 0–1
            source_versions: dict[str, str] | None = None,  # {partId: versionId}
            image_keys: list[str] | None = None,   # 1–4 sharp keyframe storage paths (optional;
                                                   # falls back to the product photos)
        ) -> LibraryDecision                       # never raises for gate failures

    It never fails the job: embedding or store errors are logged and reported in `reason`.
    """

    def __init__(self, store: LibraryStore, products: LibraryProducts, embedder: Embedder | None, *,
                 files: LibraryFiles, audit: Any = None, clock: Any = None):
        self.store, self.products, self.embedder, self.audit = store, products, embedder, audit
        self.files = files
        self._clock = clock or (lambda: datetime.now(UTC))

    # ── entry ────────────────────────────────────────────────────────────────

    async def record_scan(self, product_id: str, parts: list[dict[str, Any]], quality_passed: bool,
                          quality_score: float = 0.0, source_versions: dict[str, str] | None = None,
                          image_keys: list[str] | None = None) -> LibraryDecision:
        try:
            return await self._record_scan(product_id, parts, quality_passed, quality_score,
                                           source_versions or {}, image_keys)
        except Exception as e:  # the library is a bonus; never fail the scan job over it
            log.warning("library entry failed", extra={"product_id": product_id, "error": str(e)})
            return LibraryDecision(added=False, reason="error")

    async def _record_scan(self, product_id: str, parts: list[dict[str, Any]], quality_passed: bool,
                           quality_score: float, source_versions: dict[str, str],
                           image_keys: list[str] | None) -> LibraryDecision:
        product = await self.products.get(product_id)
        if product is None:
            return LibraryDecision(added=False, reason="product_missing")
        asset_id = library_asset_id(product_id)
        reason = None
        if not quality_passed:
            reason = "quality_failed"
        elif not is_new(product.condition_grade):
            reason = "used_item"
        elif not await self.products.share_scans(product.seller_id):
            reason = "no_consent"
        elif not [p for p in parts if p.get("id") and (p.get("glbUrl") or p.get("splatUrl"))]:
            reason = "no_parts"
        existing = await self.store.get(asset_id)
        if reason is not None:
            if existing is not None and existing.share_ok:  # consent withdrawn or item now used
                await self.store.save(replace(existing, share_ok=False, updated_at=self._clock()))
            return LibraryDecision(added=False, asset_id=existing.asset_id if existing else None, reason=reason)

        now = self._clock()
        sources = dict(existing.file_sources) if existing else {}
        try:
            copied = [await self._copy_part(asset_id, p, sources) for p in parts if p.get("id")]
        except Exception as e:  # never list an entry whose files could vanish with the seller's
            log.warning("library file copy failed", extra={"product_id": product_id, "error": str(e)})
            return LibraryDecision(added=False, asset_id=existing.asset_id if existing else None,
                                   reason="copy_failed")
        merged: dict[str, dict[str, Any]] = {p["id"]: p for p in (existing.parts if existing else [])}
        for p in copied:
            merged[p["id"]] = p
        ordered = sorted(merged.values(), key=lambda p: (p["id"] != "main", p["id"]))
        entry = existing or LibraryEntry(asset_id=asset_id, owner_shop_id=product.seller_id,
                                         source_product_id=product_id, created_at=now)
        entry = replace(
            entry, title=product.title, brand=product.brand, model=product.model, category=product.category,
            gtin=product.gtin if product.gtin and _GTIN.match(product.gtin) else None,
            part_kinds=list(dict.fromkeys(str(p.get("kind") or "exterior") for p in ordered)),
            condition_class=NEW, share_ok=True, quality_score=max(0.0, min(1.0, float(quality_score))),
            source_versions={**entry.source_versions, **source_versions}, parts=ordered,
            file_sources=sources, updated_at=now,
        )
        if self.embedder is not None and (entry.embedding is None or any(p.get("id") == "main" for p in parts)):
            entry = await self._embed_entry(entry, image_keys or product.image_keys)
        await self.store.save(entry)
        await self._audit(product.seller_id, "library.add", asset_id, {"product_id": product_id})
        return LibraryDecision(added=True, asset_id=asset_id, created=existing is None)

    async def _copy_part(self, asset_id: str, part: dict[str, Any], sources: dict[str, str]) -> dict[str, Any]:
        """Part map with every file URL replaced by a library-owned copy (each source copied once)."""
        out = {k: v for k, v in part.items() if k != "libraryAssetId"}
        for f in FILE_FIELDS:
            url = out.get(f)
            if not isinstance(url, str) or not url:
                continue
            src = hashlib.sha256(url.encode()).hexdigest()[:24]
            if src not in sources:
                sources[src] = await self.files.copy(url, library_file_key(asset_id, str(part["id"]), url))
            out[f] = sources[src]
        return out

    async def _embed_entry(self, entry: LibraryEntry, keys: list[str]) -> LibraryEntry:
        assert self.embedder is not None
        try:
            images = [await self.products.read_image(k) for k in keys[:MAX_EMBED_IMAGES]]
            image_vec = mean_vector(await self.embedder.embed_images(images)) if images else None
            text = _text(entry.title, entry.brand, entry.model)
            text_vec = normalize((await self.embedder.embed_texts([text]))[0]) if text else None
        except Exception as e:
            log.warning("library embedding failed", extra={"asset_id": entry.asset_id, "error": str(e)})
            return entry  # still findable by GTIN; next finalize retries
        _check_dim(image_vec)
        _check_dim(text_vec)
        return replace(entry, embedding=image_vec or entry.embedding, text_embedding=text_vec or entry.text_embedding,
                       embedding_model=self.embedder.model_id)

    # ── match ────────────────────────────────────────────────────────────────

    async def match(self, principal: Principal, *, product_id: str | None = None,
                    image_paths: list[str] | None = None, title: str | None = None, brand: str | None = None,
                    model: str | None = None, gtin: str | None = None,
                    part_kind: str | None = None) -> dict[str, Any]:
        """→ `{matches: [LibraryMatch json…], usedItem: bool}`. GTIN matches first, then image matches."""
        product = await self._owned(principal, product_id) if product_id else None
        if product is not None and not is_new(product.condition_grade):
            return {"matches": [], "usedItem": True}
        if image_paths:
            prefix = f"shops/{principal.uid}/"
            if not principal.is_admin and any(not p.startswith(prefix) or ".." in p for p in image_paths):
                raise PermissionDenied("Only your own uploads can be matched")
        gtin = gtin or (product.gtin if product else None)
        title = title or (product.title if product else None)
        brand = brand or (product.brand if product else None)
        model = model or (product.model if product else None)
        keys = list(image_paths or (product.image_keys if product else []))[:MAX_EMBED_IMAGES]
        exclude = library_asset_id(product_id) if product_id else None

        def keep(e: LibraryEntry) -> bool:
            return (e.asset_id != exclude and e.share_ok and e.condition_class == NEW and bool(e.parts)
                    and (part_kind is None or part_kind in e.part_kinds))

        results: list[LibraryMatch] = []
        seen: set[str] = set()
        if gtin and _GTIN.match(gtin):
            for e in await self.store.find_by_gtin(gtin, MATCH_LIMIT * 2):
                if keep(e) and e.asset_id not in seen:
                    seen.add(e.asset_id)
                    results.append(LibraryMatch(e, 1.0, "gtin"))
        if len(results) < MATCH_LIMIT and keys and self.embedder is not None:
            results += await self._image_matches(keys, _text(title, brand, model), keep, seen)
        return {"matches": [m.to_json(principal.uid) for m in results[:MATCH_LIMIT]], "usedItem": False}

    async def _image_matches(self, keys: list[str], text: str, keep, seen: set[str]) -> list[LibraryMatch]:
        assert self.embedder is not None
        try:
            images = [await self.products.read_image(k) for k in keys]
            query = mean_vector(await self.embedder.embed_images(images))
            if query is None:
                return []
            hits = await self.store.nearest(query, MATCH_LIMIT * 2, MATCH_MIN_COSINE)
            text_vec = None
            if text and any(e.text_embedding for e, _ in hits):
                text_vec = normalize((await self.embedder.embed_texts([text]))[0])
        except NotFound:
            raise InvalidInput("Some photos could not be read; upload them again") from None
        except Exception as e:
            log.warning("library image match failed", extra={"error": str(e)})
            return []
        out = []
        for e, sim in hits:
            if sim < MATCH_MIN_COSINE or not keep(e) or e.asset_id in seen:
                continue
            if e.embedding_model and e.embedding_model != self.embedder.model_id:
                continue  # different vector space
            rank = sim
            if text_vec is not None and e.text_embedding:
                rank = (1 - TEXT_WEIGHT) * sim + TEXT_WEIGHT * cosine(text_vec, e.text_embedding)
            seen.add(e.asset_id)
            out.append(LibraryMatch(e, sim, "image", rank))
        out.sort(key=lambda m: m.rank, reverse=True)
        return out

    # ── use ──────────────────────────────────────────────────────────────────

    async def use(self, principal: Principal, product_id: str, asset_id: str) -> dict[str, Any]:
        product = await self._owned(principal, product_id)
        if not is_new(product.condition_grade):
            raise Conflict("Used items need their own scan so buyers see the real wear",
                           code="used_item_must_scan")
        entry = await self.store.get(asset_id)
        if entry is None or (not entry.share_ok and entry.owner_shop_id != principal.uid and not principal.is_admin):
            raise NotFound("This 3D model is no longer in the library")
        if entry.condition_class != NEW or not entry.parts:
            raise Conflict("This 3D model can't be reused", code="library_asset_unavailable")
        if entry.source_product_id == product_id:
            raise Conflict("This is already this product's own scan", code="library_own_scan")
        parts = [{**p, "libraryAssetId": asset_id} for p in entry.parts]
        changed = await self.products.apply_library_model(product_id, asset_id, parts)
        uses = entry.uses_count
        if changed:
            await self.store.increment_uses(asset_id)
            uses += 1
            await self._audit(principal.uid, "library.use", asset_id, {"product_id": product_id})
        return {"productId": product_id, "assetId": asset_id, "modelSource": "library",
                "scanParts": parts, "usesCount": uses, "changed": changed}

    # ── helpers ──────────────────────────────────────────────────────────────

    async def _owned(self, principal: Principal, product_id: str) -> ProductInfo:
        product = await self.products.get(product_id)
        if product is None:
            raise NotFound("Product not found")
        if not principal.is_admin and product.seller_id != principal.uid:
            raise PermissionDenied("You can only use the 3D library for your own products")
        return product

    async def _audit(self, actor: str, action: str, resource: str, details: dict[str, Any]) -> None:
        if self.audit is not None:
            try:
                await self.audit.record(actor, action, resource, details=details)
            except Exception:  # noqa: S110 - audit is best effort here
                pass


def library_file_key(asset_id: str, part_id: str, url: str) -> str:
    """`library/{asset}/{part}/{hash of source}/{file name}` — immutable; a re-scan gets new keys, so
    products already using the old files keep them."""
    from urllib.parse import unquote, urlparse

    name = unquote(urlparse(url).path.rsplit("/", 1)[-1]).rsplit("/", 1)[-1]
    name = re.sub(r"[^A-Za-z0-9._-]", "_", name)[-80:] or "file"
    digest = hashlib.sha256(url.encode()).hexdigest()[:16]
    part = re.sub(r"[^A-Za-z0-9_-]", "_", part_id)[:64]
    return f"{LIBRARY_PREFIX}{asset_id}/{part}/{digest}/{name}"


def _text(*parts: str | None) -> str:
    return " ".join(p.strip() for p in parts if p and p.strip())[:300]


def _check_dim(v: list[float] | None) -> None:
    if v is not None and len(v) != EMBEDDING_DIM:
        raise ValueError(f"Embedding has {len(v)} dims; the library index expects {EMBEDDING_DIM}")


# ── Composition ───────────────────────────────────────────────────────────────


def build_library_service(settings: Any, deps: Any, *, store: LibraryStore | None = None,
                          products: LibraryProducts | None = None,
                          embedder: Embedder | None | str = "auto",
                          files: LibraryFiles | None = None) -> LibraryService:
    """Build from Settings + Deps. Embedder from env:

    OVA3D_LIBRARY_EMBEDDER = vertex | self_hosted | fake | none (default none → GTIN-only matching)
      vertex:      OVA3D_LIBRARY_VERTEX_ENDPOINT (endpoint id), OVA3D_LIBRARY_VERTEX_LOCATION
      self_hosted: OVA3D_LIBRARY_SIGLIP_URL (our Cloud Run SigLIP server, IAM ID-token auth)
    """
    if store is None or products is None:
        if settings.repository_backend == "firestore":
            from google.cloud import firestore

            from ..infrastructure.library_gcp import FirestoreLibraryProducts, FirestoreLibraryStore

            db = firestore.AsyncClient(project=settings.project_id)
            store = store or FirestoreLibraryStore(db, f"{settings.collection_prefix}library")
            products = products or FirestoreLibraryProducts(
                db, deps.storage, settings.products_collection, settings.products_seller_field, settings.bucket)
        else:
            store = store or MemoryLibraryStore()
            products = products or MemoryLibraryProducts(deps.storage)
    if embedder == "auto":
        embedder = _embedder_from_env(settings)
    files = files or StorageLibraryFiles(deps.storage, settings.bucket)
    return LibraryService(store, products, embedder, files=files, audit=getattr(deps, "audit", None))


def _embedder_from_env(settings: Any) -> Embedder | None:
    kind = os.environ.get("OVA3D_LIBRARY_EMBEDDER", "none").strip().lower()
    if kind == "vertex":
        from ..infrastructure.library_gcp import VertexSiglipEmbedder

        return VertexSiglipEmbedder(project=settings.project_id,
                                    location=os.environ.get("OVA3D_LIBRARY_VERTEX_LOCATION", settings.region),
                                    endpoint_id=os.environ["OVA3D_LIBRARY_VERTEX_ENDPOINT"])
    if kind == "self_hosted":
        from ..infrastructure.library_gcp import SelfHostedSiglipEmbedder

        return SelfHostedSiglipEmbedder(url=os.environ["OVA3D_LIBRARY_SIGLIP_URL"])
    if kind == "fake":
        if settings.is_prod_like:
            raise ValueError("The fake embedder is not allowed outside development/test")
        return FakeEmbedder()
    return None


# ── File copies ───────────────────────────────────────────────────────────────


class StorageLibraryFiles(LibraryFiles):
    """Copies into the service bucket (`deps.storage`) under `library/`, returns the stable download URL.

    Files already in that bucket (Firebase download URLs) are read directly; anything else
    (signed CDN URLs) is downloaded over HTTPS."""

    def __init__(self, storage: Any, bucket: str | None, fetch: Any = None):
        self.storage, self.bucket = storage, bucket
        self._fetch = fetch or _https_get

    async def copy(self, url: str, dest_key: str) -> str:
        from ..infrastructure.firestore import storage_path_from_url

        if await self.storage.stat(dest_key) is None:
            key = storage_path_from_url(url, self.bucket)
            if key and key.startswith(LIBRARY_PREFIX):
                return url  # already a library copy
            if key:
                info = await self.storage.stat(key)
                if info is None:
                    raise NotFound(f"Source file {key} not found")
                data, ctype = await self.storage.get(key), info.content_type
            else:
                data, ctype = await self._fetch(url)
            if len(data) > MAX_FILE_BYTES:
                raise InvalidInput("3D file too large for the library")
            await self.storage.put(dest_key, data, ctype or "application/octet-stream", immutable=True)
        return await self.storage.public_url(dest_key)


async def _https_get(url: str) -> tuple[bytes, str]:
    import httpx

    if not url.startswith("https://"):
        raise InvalidInput("Only https files can be copied into the library")
    async with httpx.AsyncClient(timeout=120, follow_redirects=True) as client:
        resp = await client.get(url)
        resp.raise_for_status()
        return resp.content, resp.headers.get("content-type", "application/octet-stream").split(";")[0]


# ── In-memory adapters (tests, local dev) ─────────────────────────────────────


class MemoryLibraryStore(LibraryStore):
    def __init__(self) -> None:
        self.entries: dict[str, LibraryEntry] = {}

    async def get(self, asset_id: str) -> LibraryEntry | None:
        e = self.entries.get(asset_id)
        return replace(e) if e else None

    async def save(self, entry: LibraryEntry) -> None:
        self.entries[entry.asset_id] = replace(entry)

    def _searchable(self) -> list[LibraryEntry]:
        return [e for e in self.entries.values() if e.share_ok and e.condition_class == NEW]

    async def find_by_gtin(self, gtin: str, limit: int) -> list[LibraryEntry]:
        return [replace(e) for e in self._searchable() if e.gtin == gtin][:limit]

    async def nearest(self, embedding: list[float], limit: int, min_cosine: float) -> list[tuple[LibraryEntry, float]]:
        scored = [(replace(e), cosine(embedding, e.embedding)) for e in self._searchable() if e.embedding]
        scored = [s for s in scored if s[1] >= min_cosine]
        return sorted(scored, key=lambda s: s[1], reverse=True)[:limit]

    async def increment_uses(self, asset_id: str) -> None:
        self.entries[asset_id].uses_count += 1


class MemoryLibraryProducts(LibraryProducts):
    def __init__(self, storage: Any = None) -> None:
        self.storage = storage
        self.products: dict[str, ProductInfo] = {}
        self.consents: dict[str, bool] = {}
        self.written: dict[str, dict[str, Any]] = {}
        self.images: dict[str, bytes] = {}

    async def get(self, product_id: str) -> ProductInfo | None:
        p = self.products.get(product_id)
        return replace(p) if p else None

    async def share_scans(self, seller_id: str) -> bool:
        return self.consents.get(seller_id, False)

    async def apply_library_model(self, product_id: str, asset_id: str, parts: list[dict[str, Any]]) -> bool:
        p = self.products[product_id]
        if not is_new(p.condition_grade):
            raise Conflict("Used items need their own scan", code="used_item_must_scan")
        if p.library_asset_id == asset_id and p.model_source == "library":
            return False
        main = next((x for x in parts if x.get("id") == "main"), parts[0])
        p.library_asset_id, p.model_source = asset_id, "library"
        self.written[product_id] = {"scanParts": parts, "modelSource": "library", "libraryAssetId": asset_id,
                                    "model3dUrl": main.get("glbUrl"), "model3dIosUrl": main.get("usdzUrl")}
        return True

    async def read_image(self, key: str) -> bytes:
        if key in self.images:
            return self.images[key]
        if self.storage is None:
            raise NotFound(f"Image {key} not found")
        return await self.storage.get(key)


class FakeEmbedder(Embedder):
    """Deterministic: the same bytes/text give the same unit vector. `vectors` pins exact ones."""

    model_id = "fake-siglip"

    def __init__(self, vectors: dict[bytes | str, list[float]] | None = None) -> None:
        self.vectors = vectors or {}
        self.calls = 0

    def _vec(self, key: bytes | str) -> list[float]:
        if key in self.vectors:
            return normalize(list(self.vectors[key]))
        seed = hashlib.sha256(key if isinstance(key, bytes) else key.encode()).digest()
        out, i = [], 0
        while len(out) < EMBEDDING_DIM:
            block = hashlib.sha256(seed + i.to_bytes(4, "big")).digest()
            out += [(b - 127.5) / 127.5 for b in block]
            i += 1
        return normalize(out[:EMBEDDING_DIM])

    async def embed_images(self, images: list[bytes]) -> list[list[float]]:
        self.calls += 1
        return [self._vec(b) for b in images]

    async def embed_texts(self, texts: list[str]) -> list[list[float]]:
        self.calls += 1
        return [self._vec(t) for t in texts]
