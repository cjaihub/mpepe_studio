"""3D Editor use cases.

Versioning model
  * Every save creates a new immutable version (status=draft) whose parent is the previous draft.
  * Geometry lives in `base_assets` (content-addressed, shared between versions).
  * Material/texture edits are stored as `edit_state` and baked into GLBs on preview/publish.
  * Lighting and camera are viewer settings and are never baked.
  * Optimistic concurrency: every mutating call carries the model `revision` (HTTP If-Match).
"""

from __future__ import annotations

import asyncio
from typing import Any

from pydantic import BaseModel, Field

from ..domain.errors import Conflict, InvalidInput, NotFound, PreconditionRequired, QualityGateFailed
from ..domain.models import (
    AssetKind,
    Camera,
    JobKind,
    Lighting,
    MaterialEdit,
    Model3D,
    ModelStatus,
    ModelVersion,
    Principal,
    VersionSource,
    VersionStatus,
)
from ..infrastructure.media import inspect_image, sniff
from .access import owned_product
from .assets import manifest, put_asset, render, shop_model_urls
from .deps import Deps
from .generation import GenerationService, JobTicket
from .media_rules import TEXTURE_TYPES


class EditPatch(BaseModel):
    materials: list[MaterialEdit] | None = Field(default=None, max_length=64)
    lighting: Lighting | None = None
    camera: Camera | None = None
    note: str | None = Field(default=None, max_length=280)


class EditorService:
    def __init__(self, deps: Deps, generation: GenerationService):
        self.deps = deps
        self.generation = generation

    # ── Loading ─────────────────────────────────────────────────────────
    async def _model(self, principal: Principal, product_id: str) -> Model3D:
        await owned_product(self.deps, principal, product_id)
        model = await self.deps.models.get(product_id)
        if model is None:
            raise NotFound("This product has no 3D model yet")
        return model

    async def _version(self, product_id: str, version_id: str | None) -> ModelVersion:
        if not version_id:
            raise NotFound("No version available")
        v = await self.deps.versions.get(product_id, version_id)
        if v is None:
            raise NotFound("Version not found")
        return v

    @staticmethod
    def _check_rev(model: Model3D, expected: int | None) -> None:
        if expected is None:
            raise PreconditionRequired("Send If-Match with the model revision from the editor")
        if model.revision != expected:
            raise Conflict("The model changed since you opened it; reload to see the latest",
                           details={"current_revision": model.revision})

    async def open(self, principal: Principal, product_id: str) -> dict[str, Any]:
        model = await self._model(principal, product_id)
        draft_id = model.draft_version_id or model.published_version_id
        draft = await self._version(product_id, draft_id)
        job = await self.deps.jobs.get(model.active_job_id) if model.active_job_id else None
        return {
            "model": _model_view(model),
            "draft": _version_view(draft),
            "assets": await manifest(self.deps, draft, public=False),
            "material_count": draft.analysis.get("mesh_stats", {}).get("materials"),
            "active_job": job.model_dump(mode="json", include={"job_id", "kind", "status", "progress"})
            if job and not job.status.terminal else None,
            "revision": model.revision,
        }

    # ── Saving edits ────────────────────────────────────────────────────
    async def save(self, principal: Principal, product_id: str, expected_rev: int | None,
                   patch: EditPatch) -> tuple[Model3D, ModelVersion]:
        model = await self._model(principal, product_id)
        self._check_rev(model, expected_rev)
        current = await self._version(product_id, model.draft_version_id or model.published_version_id)
        state = current.edit_state.model_copy(deep=True)
        if patch.materials:
            limit = current.analysis.get("mesh_stats", {}).get("materials")
            for m in patch.materials:
                if limit is not None and m.index >= limit:
                    raise InvalidInput(f"Material {m.index} does not exist (model has {limit})")
                if m.base_color_texture_key and not m.base_color_texture_key.startswith(
                        f"{self.deps.settings.assets_prefix}/{product_id}/textures/"):
                    raise InvalidInput("Texture must be uploaded through the textures endpoint")
            state.materials = state.merged_materials(patch.materials)
        if patch.lighting:
            state.lighting = patch.lighting
        if patch.camera:
            state.camera = patch.camera
        if state == current.edit_state:
            return model, current
        version = ModelVersion(
            product_id=product_id, number=model.next_version_number(), source=VersionSource.EDIT,
            parent_version_id=current.version_id, base_assets=current.base_assets, edit_state=state,
            quality=current.quality, analysis=current.analysis, created_by=principal.uid, note=patch.note,
        )
        if not patch.materials:  # lighting/camera only → geometry & materials unchanged
            version.rendered_assets = current.rendered_assets
            version.rendered_edit_hash = current.rendered_edit_hash
        model.draft_version_id = version.version_id
        await self.deps.versions.save(version)
        model = await self.deps.models.save(model, expected_rev)
        await self.deps.audit.record(principal.uid, "model.edit", product_id,
                                     details={"version": version.version_id,
                                              "fields": [k for k, v in patch.model_dump().items() if v]})
        return model, version

    async def upload_texture(self, principal: Principal, product_id: str, expected_rev: int | None,
                             material_index: int, data: bytes) -> tuple[Model3D, ModelVersion]:
        await self._model(principal, product_id)
        s = self.deps.settings
        if len(data) > s.max_texture_bytes:
            raise InvalidInput(f"Texture must be under {s.max_texture_bytes // 2**20} MB")
        mime = sniff(data)
        if mime not in TEXTURE_TYPES:
            raise InvalidInput("Texture must be PNG, JPEG or WebP")
        facts = await asyncio.to_thread(inspect_image, data)
        if max(facts.width, facts.height) > 4096 or min(facts.width, facts.height) < 64:
            raise InvalidInput("Texture must be between 64 and 4096 pixels per side")
        scan = await self.deps.scanner.scan(data)
        if not scan.clean:
            await self.deps.audit.record(principal.uid, "malware_detected", product_id, "blocked",
                                         {"signature": scan.signature})
            raise InvalidInput("The file failed the security scan")
        ext = mime.split("/")[1].replace("jpeg", "jpg")
        sha_asset = await put_asset(self.deps, f"{product_id}/textures", data, AssetKind.PREVIEW, ext=ext,
                                    content_type=mime)
        return await self.save(principal, product_id, expected_rev, EditPatch(
            materials=[MaterialEdit(index=material_index, base_color_texture_key=sha_asset.key,
                                    base_color=None)],
            note="Texture replaced",
        ))

    async def upload_texture_from_path(self, principal: Principal, product_id: str, expected_rev: int | None,
                                       material_index: int, storage_path: str) -> tuple[Model3D, ModelVersion]:
        """Texture the seller already uploaded next to the product (shops/{uid}/products/{pid}/…)."""
        import posixpath

        product = await owned_product(self.deps, principal, product_id)
        prefix = self.deps.settings.media_prefix(product.seller_id, product_id)
        if posixpath.normpath(storage_path) != storage_path or not storage_path.startswith(prefix):
            raise InvalidInput("Texture must be uploaded to this product's folder")
        info = await self.deps.storage.stat(storage_path)
        if info is None:
            raise InvalidInput("Texture not found")
        if info.size > self.deps.settings.max_texture_bytes:
            raise InvalidInput(f"Texture must be under {self.deps.settings.max_texture_bytes // 2**20} MB")
        return await self.upload_texture(principal, product_id, expected_rev, material_index,
                                         await self.deps.storage.get(storage_path))

    # ── Preview / publish / revert ──────────────────────────────────────
    async def preview(self, principal: Principal, product_id: str) -> dict[str, Any]:
        model = await self._model(principal, product_id)
        version = await self._version(product_id, model.draft_version_id or model.published_version_id)
        before = version.rendered_edit_hash
        version = await render(self.deps, version)
        if version.rendered_edit_hash != before:
            await self.deps.versions.save(version)
        return await manifest(self.deps, version, public=False)

    async def publish(self, principal: Principal, product_id: str, expected_rev: int | None,
                      version_id: str | None = None, override_quality: bool = False) -> ModelVersion:
        d = self.deps
        model = await self._model(principal, product_id)
        self._check_rev(model, expected_rev)
        version = await self._version(product_id, version_id or model.draft_version_id)
        if version.status == VersionStatus.PUBLISHED:
            return version
        if not (version.quality and version.quality.passed):
            if not (override_quality and principal.is_admin):
                raise QualityGateFailed(
                    "This model didn't pass the quality check yet",
                    details={"tips": version.quality.tips if version.quality else [],
                             "score": version.quality.score if version.quality else None})
        version = await render(d, version)
        glb_url, usdz_url = await shop_model_urls(d, version)
        previous_id = model.published_version_id
        previous_url = model.published_url
        version.status = VersionStatus.PUBLISHED
        version.published_at = d.now()
        await d.versions.save(version)
        model.previous_published_version_id = previous_id
        model.published_version_id = version.version_id
        model.draft_version_id = version.version_id
        model.status = ModelStatus.PUBLISHED
        model.published_url = glb_url
        try:
            await d.models.save(model, expected_rev)
        except Conflict:
            version.status, version.published_at = VersionStatus.DRAFT, None
            await d.versions.save(version)
            raise
        # Show it in 3D Shops. A seller's own uploaded GLB is replaced only when they publish here.
        product = await d.catalog.get(product_id)
        if product and product.model3d_url and product.model3d_url not in (previous_url, glb_url):
            await d.audit.record(principal.uid, "model.publish.replaced_upload", product_id,
                                 details={"previous_url_kind": "seller_upload"})
        await d.catalog.set_published_model(product_id, glb_url, usdz_url, version.version_id)
        if previous_id and previous_id != version.version_id:
            prev = await d.versions.get(product_id, previous_id)
            if prev:
                prev.status = VersionStatus.ARCHIVED
                await d.versions.save(prev)
        await d.audit.record(principal.uid, "model.publish", product_id,
                             details={"version": version.version_id, "override": override_quality})
        return version

    async def revert(self, principal: Principal, product_id: str, expected_rev: int | None,
                     version_id: str | None = None, publish: bool = False) -> ModelVersion:
        model = await self._model(principal, product_id)
        self._check_rev(model, expected_rev)
        target_id = version_id or model.previous_published_version_id
        if not target_id:
            current = await self._version(product_id, model.draft_version_id)
            target_id = current.parent_version_id
        target = await self._version(product_id, target_id)
        version = ModelVersion(
            product_id=product_id, number=model.next_version_number(), source=VersionSource.REVERT,
            parent_version_id=target.version_id, base_assets=target.base_assets,
            rendered_assets=target.rendered_assets, rendered_edit_hash=target.rendered_edit_hash,
            edit_state=target.edit_state, quality=target.quality, analysis=target.analysis,
            created_by=principal.uid, note=f"Restored version {target.number}",
        )
        model.draft_version_id = version.version_id
        await self.deps.versions.save(version)
        model = await self.deps.models.save(model, expected_rev)
        await self.deps.audit.record(principal.uid, "model.revert", product_id,
                                     details={"to": target.version_id, "new": version.version_id})
        if publish:
            return await self.publish(principal, product_id, model.revision, version.version_id)
        return version

    # ── Versions ────────────────────────────────────────────────────────
    async def versions(self, principal: Principal, product_id: str, limit: int = 50) -> list[dict[str, Any]]:
        await self._model(principal, product_id)
        return [_version_view(v) for v in await self.deps.versions.list(product_id, limit)]

    async def delete_version(self, principal: Principal, product_id: str, version_id: str) -> None:
        d = self.deps
        model = await self._model(principal, product_id)
        if version_id in (model.published_version_id, model.draft_version_id):
            raise Conflict("You can't delete the live version or the one you're editing")
        version = await self._version(product_id, version_id)
        await d.versions.delete(product_id, version_id)
        await d.audit.record(principal.uid, "version.delete", product_id, details={"version": version_id})
        await self._collect_garbage(product_id, version)

    async def _collect_garbage(self, product_id: str, removed: ModelVersion) -> None:
        """Delete blobs no remaining version references (assets are per-product, content-addressed)."""
        remaining = await self.deps.versions.list(product_id, limit=500)
        if len(remaining) >= 500:
            return  # too many to be sure; the nightly GC job handles it
        used = {a.key for v in remaining for a in [*v.base_assets, *v.rendered_assets]}
        used |= {m.base_color_texture_key for v in remaining for m in v.edit_state.materials
                 if m.base_color_texture_key}
        removed_keys = {a.key for a in [*removed.base_assets, *removed.rendered_assets]}
        removed_keys |= {m.base_color_texture_key for m in removed.edit_state.materials
                         if m.base_color_texture_key}
        for key in removed_keys - used:
            await self.deps.storage.delete(key)

    # ── AI / processing jobs ────────────────────────────────────────────
    async def ai_improve(self, principal: Principal, product_id: str) -> JobTicket:
        return await self.generation.follow_up(principal, product_id, JobKind.IMPROVE)

    async def ai_regenerate(self, principal: Principal, product_id: str) -> JobTicket:
        return await self.generation.follow_up(principal, product_id, JobKind.REGENERATE)

    async def compress(self, principal: Principal, product_id: str) -> JobTicket:
        return await self.generation.follow_up(principal, product_id, JobKind.COMPRESS)

    async def export(self, principal: Principal, product_id: str, formats: list[str],
                     version_id: str | None = None) -> dict[str, Any]:
        model = await self._model(principal, product_id)
        version = await self._version(product_id, version_id or model.draft_version_id
                                      or model.published_version_id)
        version = await render(self.deps, version)
        await self.deps.versions.save(version)
        have = {a.kind.value for a in version.rendered_assets}
        missing = [f for f in formats if f not in have]
        if not missing:
            return {"ready": True, "assets": await manifest(self.deps, version, public=False)}
        ticket = await self.generation.follow_up(principal, product_id, JobKind.EXPORT,
                                                 base_version_id=version.version_id, export_formats=missing)
        return {"ready": False, "job": ticket.job.model_dump(mode="json") if ticket.job else None}


def _model_view(m: Model3D) -> dict[str, Any]:
    return m.model_dump(mode="json", exclude={"source_media_keys", "media_fingerprint", "product_revision"})


def _version_view(v: ModelVersion) -> dict[str, Any]:
    return {
        "version_id": v.version_id,
        "number": v.number,
        "status": v.status.value,
        "source": v.source.value,
        "parent_version_id": v.parent_version_id,
        "created_at": v.created_at.isoformat(),
        "published_at": v.published_at.isoformat() if v.published_at else None,
        "note": v.note,
        "quality": v.quality.model_dump(mode="json") if v.quality else None,
        "edit_state": v.edit_state.model_dump(mode="json"),
        "triangles_lod0": next((a.triangles for a in v.base_assets if a.kind == AssetKind.GLB and a.lod == 0), None),
        "formats": sorted({a.kind.value for a in (v.rendered_assets or v.base_assets)}),
    }

