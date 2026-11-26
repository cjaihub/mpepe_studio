"""Google Cloud adapters for the 3D library (application/library.py).

* `FirestoreLibraryStore` – `three_d_library` with a Firestore vector index on `embedding`
  (COSINE, 768-d; see firestore.indexes.json). Firestore returns cosine *distance* (1 − cos).
* `FirestoreLibraryProducts` – reads `products/{id}` and `biz_shops/{uid}.consents`, writes the
  server-only library fields in a transaction.
* `VertexSiglipEmbedder` – SigLIP deployed on a Vertex AI endpoint (Model Garden / custom
  container). `SelfHostedSiglipEmbedder` – the same model on our own Cloud Run GPU service.
  Both speak one wire format so switching does not change stored vectors:

    POST {"instances": [{"image_bytes": "<base64>"} | {"text": "…"}]}
    →    {"predictions": [{"embedding": [768 floats]}]}
"""

from __future__ import annotations

import asyncio
import base64
from dataclasses import fields
from typing import Any

import httpx

from ..application.library import (
    Embedder,
    LibraryEntry,
    LibraryProducts,
    LibraryStore,
    ProductInfo,
    is_new,
)
from ..domain.errors import Conflict, NotFound, ProviderError
from .firestore import storage_path_from_url, without_library_model_fields


def _fs():
    from google.cloud import firestore

    return firestore


_ENTRY_FIELDS = {f.name for f in fields(LibraryEntry)}


def _vector(v: list[float] | None) -> Any:
    if v is None:
        return None
    from google.cloud.firestore_v1.vector import Vector

    return Vector(v)


def _entry(asset_id: str, d: dict[str, Any]) -> LibraryEntry:
    d = {k: v for k, v in d.items() if k in _ENTRY_FIELDS}
    for k in ("embedding", "text_embedding"):
        if d.get(k) is not None:
            d[k] = [float(x) for x in d[k]]
    d["asset_id"] = asset_id
    return LibraryEntry(**d)


class FirestoreLibraryStore(LibraryStore):
    def __init__(self, db: Any, collection: str = "three_d_library"):
        self.db, self.collection = db, collection

    def _col(self):
        return self.db.collection(self.collection)

    def _searchable(self):
        from google.cloud.firestore_v1.base_query import FieldFilter

        return (self._col().where(filter=FieldFilter("share_ok", "==", True))
                .where(filter=FieldFilter("condition_class", "==", "new")))

    async def get(self, asset_id: str) -> LibraryEntry | None:
        snap = await self._col().document(asset_id).get()
        return _entry(asset_id, snap.to_dict() or {}) if snap.exists else None

    async def save(self, entry: LibraryEntry) -> None:
        d = {f: getattr(entry, f) for f in _ENTRY_FIELDS if f not in ("asset_id", "uses_count")}
        d["embedding"] = _vector(entry.embedding)
        d["text_embedding"] = _vector(entry.text_embedding)
        # uses_count is only ever changed by increment_uses, so a re-scan never resets it.
        ref = self._col().document(entry.asset_id)
        snap = await ref.get()
        if not snap.exists:
            d["uses_count"] = entry.uses_count
        await ref.set(d, merge=True)

    async def find_by_gtin(self, gtin: str, limit: int) -> list[LibraryEntry]:
        from google.cloud.firestore_v1.base_query import FieldFilter

        q = self._searchable().where(filter=FieldFilter("gtin", "==", gtin)).limit(limit)
        return [_entry(s.id, s.to_dict() or {}) for s in await q.get()]

    async def nearest(self, embedding: list[float], limit: int, min_cosine: float) -> list[tuple[LibraryEntry, float]]:
        from google.cloud.firestore_v1.base_vector_query import DistanceMeasure

        q = self._searchable().find_nearest(
            vector_field="embedding", query_vector=_vector(embedding), distance_measure=DistanceMeasure.COSINE,
            limit=limit, distance_result_field="vector_distance", distance_threshold=1.0 - min_cosine,
        )
        out = []
        for s in await q.get():
            d = s.to_dict() or {}
            out.append((_entry(s.id, d), 1.0 - float(d.get("vector_distance", 1.0))))
        return out

    async def increment_uses(self, asset_id: str) -> None:
        fs = _fs()
        await self._col().document(asset_id).update({"uses_count": fs.Increment(1)})


class FirestoreLibraryProducts(LibraryProducts):
    OWNER_FALLBACKS = ("userId", "uid")

    def __init__(self, db: Any, storage: Any, collection: str = "products", seller_field: str = "ownerId",
                 bucket: str | None = None, shops_collection: str = "biz_shops"):
        self.db, self.storage, self.collection, self.seller_field = db, storage, collection, seller_field
        self.bucket, self.shops_collection = bucket, shops_collection

    async def get(self, product_id: str) -> ProductInfo | None:
        snap = await self.db.collection(self.collection).document(product_id).get()
        if not snap.exists:
            return None
        d = snap.to_dict() or {}
        owner = next((d.get(f) for f in (self.seller_field, *self.OWNER_FALLBACKS) if d.get(f)), "")
        urls = [u for u in [d.get("imageUrl"), *(d.get("imageUrls") or [])] if isinstance(u, str) and u]
        keys = list(dict.fromkeys(k for k in (storage_path_from_url(u, self.bucket) for u in urls) if k))
        cond = d.get("condition") if isinstance(d.get("condition"), dict) else {}
        return ProductInfo(
            product_id=product_id, seller_id=str(owner), title=str(d.get("name") or d.get("title") or ""),
            brand=_str(d.get("brand")), model=_str(d.get("modelName") or d.get("model")),
            category=_str(d.get("category")), gtin=_str(d.get("gtin") or d.get("barcode")),
            condition_grade=_str(cond.get("grade")), image_keys=keys,
            model_source=_str(d.get("modelSource")), library_asset_id=_str(d.get("libraryAssetId")),
        )

    async def share_scans(self, seller_id: str) -> bool:
        if not seller_id:
            return False
        snap = await self.db.collection(self.shops_collection).document(seller_id).get()
        consents = (snap.to_dict() or {}).get("consents") if snap.exists else None
        return isinstance(consents, dict) and consents.get("shareScans") is True

    async def apply_library_model(self, product_id: str, asset_id: str, parts: list[dict[str, Any]]) -> bool:
        fs = _fs()
        ref = self.db.collection(self.collection).document(product_id)
        main = next((p for p in parts if p.get("id") == "main"), parts[0])

        @fs.async_transactional
        async def tx_fn(tx) -> bool:
            snap = await ref.get(transaction=tx)
            if not snap.exists:
                raise NotFound("Product not found")
            d = snap.to_dict() or {}
            cond = d.get("condition") if isinstance(d.get("condition"), dict) else {}
            if not is_new(cond.get("grade")):
                raise Conflict("Used items need their own scan", code="used_item_must_scan")
            if d.get("libraryAssetId") == asset_id and d.get("modelSource") == "library":
                return False
            tx.update(ref, {
                "scanParts": parts, "modelSource": "library", "libraryAssetId": asset_id,
                "model3dUrl": main.get("glbUrl") or fs.DELETE_FIELD,
                "model3dIosUrl": main.get("usdzUrl") or fs.DELETE_FIELD,
                "model3dVersionId": fs.DELETE_FIELD, "model3dSource": "oneova_library",
                "updatedAt": fs.SERVER_TIMESTAMP, **without_library_model_fields(),
            })
            return True

        return await tx_fn(self.db.transaction())

    async def read_image(self, key: str) -> bytes:
        return await self.storage.get(key)


def _str(v: Any) -> str | None:
    return v.strip() or None if isinstance(v, str) else None


# ── Embedders ─────────────────────────────────────────────────────────────────


class _HttpSiglipEmbedder(Embedder):
    model_id = "siglip-so400m-768"  # change only together with a full re-embed of the library
    batch = 8

    def __init__(self, timeout_s: float = 30.0):
        self._client: httpx.AsyncClient | None = None
        self.timeout_s = timeout_s

    def client(self) -> httpx.AsyncClient:
        if self._client is None:
            self._client = httpx.AsyncClient(timeout=self.timeout_s)
        return self._client

    async def aclose(self) -> None:
        if self._client is not None:
            await self._client.aclose()

    def _endpoint(self) -> str:
        raise NotImplementedError

    async def _auth(self) -> dict[str, str]:
        raise NotImplementedError

    async def _predict(self, instances: list[dict[str, Any]]) -> list[list[float]]:
        out: list[list[float]] = []
        for i in range(0, len(instances), self.batch):
            chunk = instances[i:i + self.batch]
            resp = await self.client().post(self._endpoint(), json={"instances": chunk}, headers=await self._auth())
            if resp.status_code >= 400:
                raise ProviderError(f"Embedding service returned {resp.status_code}",
                                    retryable=resp.status_code >= 500 or resp.status_code == 429)
            preds = resp.json().get("predictions") or []
            if len(preds) != len(chunk):
                raise ProviderError("Embedding service returned the wrong number of vectors", retryable=False)
            out += [[float(x) for x in (p["embedding"] if isinstance(p, dict) else p)] for p in preds]
        return out

    async def embed_images(self, images: list[bytes]) -> list[list[float]]:
        return await self._predict([{"image_bytes": base64.b64encode(b).decode()} for b in images])

    async def embed_texts(self, texts: list[str]) -> list[list[float]]:
        return await self._predict([{"text": t} for t in texts])


class VertexSiglipEmbedder(_HttpSiglipEmbedder):
    """SigLIP on a Vertex AI endpoint (`:rawPredict`, OAuth access token)."""

    def __init__(self, project: str | None, location: str, endpoint_id: str, timeout_s: float = 30.0):
        super().__init__(timeout_s)
        if not project or not endpoint_id:
            raise ValueError("Vertex SigLIP embedder needs project and endpoint id")
        self.project, self.location, self.endpoint_id = project, location, endpoint_id
        self._creds: Any = None

    def _endpoint(self) -> str:
        loc = self.location
        return (f"https://{loc}-aiplatform.googleapis.com/v1/projects/{self.project}"
                f"/locations/{loc}/endpoints/{self.endpoint_id}:rawPredict")

    async def _auth(self) -> dict[str, str]:
        import google.auth
        import google.auth.transport.requests

        if self._creds is None:
            self._creds, _ = google.auth.default(scopes=["https://www.googleapis.com/auth/cloud-platform"])
        if not self._creds.valid:
            await asyncio.to_thread(self._creds.refresh, google.auth.transport.requests.Request())
        return {"Authorization": f"Bearer {self._creds.token}"}


class SelfHostedSiglipEmbedder(_HttpSiglipEmbedder):
    """SigLIP on our own Cloud Run GPU service (`POST {url}/v1/embed`, IAM ID token)."""

    def __init__(self, url: str, timeout_s: float = 30.0):
        super().__init__(timeout_s)
        self.url = url.rstrip("/")

    def _endpoint(self) -> str:
        return f"{self.url}/v1/embed"

    async def _auth(self) -> dict[str, str]:
        import google.auth.transport.requests
        from google.oauth2 import id_token

        token = await asyncio.to_thread(id_token.fetch_id_token, google.auth.transport.requests.Request(), self.url)
        return {"Authorization": f"Bearer {token}"}
