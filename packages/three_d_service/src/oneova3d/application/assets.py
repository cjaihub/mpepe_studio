"""Asset pipeline helpers: content-addressed storage, edit rendering, delivery manifests."""

from __future__ import annotations

import asyncio
import hashlib
import json

from ..domain.errors import InvalidInput
from ..domain.glb import Glb
from ..domain.models import AssetKind, AssetRef, ModelVersion, VersionStatus
from .deps import Deps

CONTENT_TYPES = {
    AssetKind.GLB: ("glb", "model/gltf-binary"),
    AssetKind.USDZ: ("usdz", "model/vnd.usdz+zip"),
}


async def put_asset(
    deps: Deps, product_id: str, data: bytes, kind: AssetKind, *, ext: str | None = None,
    content_type: str | None = None, lod: int | None = None, triangles: int | None = None,
) -> AssetRef:
    """Immutable, content-addressed: the same bytes are stored once and cached forever by the CDN."""
    sha = hashlib.sha256(data).hexdigest()
    d_ext, d_ct = CONTENT_TYPES.get(kind, ("bin", "application/octet-stream"))
    ext, content_type = ext or d_ext, content_type or d_ct
    key = f"{deps.settings.assets_prefix}/{product_id}/{sha}.{ext}"
    if await deps.storage.stat(key) is None:
        await deps.storage.put(key, data, content_type, immutable=True)
    return AssetRef(kind=kind, key=key, sha256=sha, size=len(data), content_type=content_type, lod=lod,
                    triangles=triangles)


async def promote(deps: Deps, product_id: str, work_key: str, kind: AssetKind, **kw) -> AssetRef:
    data = await deps.storage.get(work_key)
    if kind == AssetKind.GLB and kw.get("triangles") is None:
        kw["triangles"] = Glb.parse(data).stats().triangles
    return await put_asset(deps, product_id, data, kind, **kw)


def edit_hash(version: ModelVersion) -> str:
    payload = json.dumps([m.model_dump(mode="json") for m in version.edit_state.materials], sort_keys=True)
    return hashlib.sha256(payload.encode()).hexdigest()[:32]


async def render(deps: Deps, version: ModelVersion) -> ModelVersion:
    """Bake material/texture edits into every GLB LOD. Lighting & camera are viewer settings, not baked."""
    h = edit_hash(version)
    if version.rendered_assets and version.rendered_edit_hash == h:
        return version
    if not version.edit_state.materials:
        version.rendered_assets = list(version.base_assets)
        version.rendered_edit_hash = h
        return version
    tex_keys = {m.base_color_texture_key for m in version.edit_state.materials if m.base_color_texture_key}
    textures: dict[str, tuple[bytes, str]] = {}
    for key in tex_keys:
        info = await deps.storage.stat(key)
        if info is None:
            raise InvalidInput("A texture used by this version no longer exists")
        textures[key] = (await deps.storage.get(key), info.content_type)

    async def bake(asset: AssetRef) -> AssetRef | None:
        if asset.kind != AssetKind.GLB:
            # USDZ goes stale when materials change; previews/thumbnails stay.
            return None if asset.kind == AssetKind.USDZ else asset
        if asset.size > deps.settings.max_edit_glb_bytes:
            raise InvalidInput("Model is too large to edit in place; run Compress first")
        glb = Glb.parse(await deps.storage.get(asset.key))
        glb.apply_material_edits(version.edit_state.materials, textures)
        return await put_asset(deps, version.product_id, glb.to_bytes(), AssetKind.GLB, lod=asset.lod,
                               triangles=asset.triangles)

    baked = await asyncio.gather(*(bake(a) for a in version.base_assets))
    version.rendered_assets = [a for a in baked if a is not None]
    version.rendered_edit_hash = h
    return version


SHOP_GLB_MAX_BYTES = 8 * 1024 * 1024  # Product3DViewer loads one file; keep it phone-friendly


async def shop_model_urls(deps: Deps, version: ModelVersion) -> tuple[str, str | None]:
    """URLs written to products/{id}.model3dUrl / model3dIosUrl: the most detailed LOD that is
    still light enough for the 3D Shops feed, plus USDZ for iOS AR Quick Look."""
    assets = version.rendered_assets or version.base_assets
    glbs = sorted((a for a in assets if a.kind == AssetKind.GLB), key=lambda a: a.lod or 0)
    if not glbs:
        raise InvalidInput("This version has no GLB to publish")
    glb = next((a for a in glbs if a.size <= SHOP_GLB_MAX_BYTES), glbs[-1])
    usdz = next((a for a in assets if a.kind == AssetKind.USDZ), None)
    return await deps.storage.public_url(glb.key), (await deps.storage.public_url(usdz.key) if usdz else None)


async def manifest(deps: Deps, version: ModelVersion, *, public: bool) -> dict:
    """URLs the viewer needs. Published → signed CDN URLs (immutable, long TTL);
    drafts/previews → short-lived signed storage URLs."""
    s = deps.settings
    assets = version.rendered_assets or version.base_assets

    async def url(key: str) -> str:
        if public and version.status == VersionStatus.PUBLISHED:
            if deps.cdn is not None:
                return deps.cdn.sign(key, s.published_url_ttl_s)
            return await deps.storage.public_url(key)
        return await deps.storage.signed_url(key, s.signed_url_ttl_s)

    glbs = sorted((a for a in assets if a.kind == AssetKind.GLB), key=lambda a: a.lod or 0)
    usdz = next((a for a in assets if a.kind == AssetKind.USDZ), None)
    poster = next((a for a in assets if a.kind == AssetKind.THUMBNAIL), None)
    previews = [a for a in assets if a.kind == AssetKind.PREVIEW]
    return {
        "product_id": version.product_id,
        "version_id": version.version_id,
        "version_number": version.number,
        "status": version.status.value,
        "lods": [{"lod": a.lod or 0, "url": await url(a.key), "bytes": a.size, "triangles": a.triangles}
                 for a in glbs],
        "usdz": {"url": await url(usdz.key), "bytes": usdz.size} if usdz else None,
        "poster": await url(poster.key) if poster else None,
        "previews": [await url(a.key) for a in previews],
        "lighting": version.edit_state.lighting.model_dump(mode="json"),
        "camera": version.edit_state.camera.model_dump(mode="json"),
        "quality": version.quality.model_dump(mode="json") if version.quality else None,
        "url_ttl_s": s.published_url_ttl_s if public else s.signed_url_ttl_s,
    }
