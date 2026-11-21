"""Live-scan pipeline stages (JobKind.SCAN). Contract: docs/shops3d/live-scan/contract.md §3.

scan_ingest → scan_masks → scan_poses → scan_splat → scan_mesh → scan_texture → scan_defects →
scan_fill, then the shared optimize → validate → export → finalize. Like every stage, each one
is idempotent and checkpoints its outputs in `job.artifacts`; GPU work goes through the AI
Router to Oneova's own model server (packages/three_d_model_server).

Reconstruction, not generation: the mesh and its texture come from the seller's real frames.
Generative gap fill only touches surfaces the camera never saw (reported as notFilmedRatio).
"""

from __future__ import annotations

import asyncio
import io
import json
import logging
import posixpath
from typing import TYPE_CHECKING, Any

from ..ai_router import Capability
from ..domain.errors import Conflict, InvalidInput, NoProviderAvailable, ProviderError, UnsafeContent
from ..domain.glb import Glb
from ..domain.models import AssetKind, ModelStatus, ModelVersion, ScanStatus, VersionStatus
from ..domain.scan import (
    DefectBox,
    ScanRules,
    ai_defect,
    camera_ray,
    cast_ray,
    crop_rect,
    glb_triangles,
    parse_defect_boxes,
    sample_evenly,
    scan_part_entry,
    validate_manifest,
)
from ..infrastructure.media import sniff
from ..ports import ScanFinalized
from .assets import promote, put_asset, shop_model_urls

if TYPE_CHECKING:
    from .pipeline import StageContext

log = logging.getLogger(__name__)

MAX_MANIFEST_BYTES = 2 * 1024 * 1024
MIN_REGISTERED_FRAMES = 20
PYTHON_RAYCAST_MAX_TRIANGLES = 20_000

SCAN_MODERATION_PROMPT = """These frames come from a seller's video of ONE item for sale on a general marketplace.
Return JSON: {"safe": bool, "labels": [policy labels violated, e.g. "weapon", "adult", "drugs", "hate"]}.
People or rooms in the background are fine; judge the item being sold."""

DEFECT_PROMPT = """You are checking a USED item for sale. The images are frames 0..{last} of one video of it.
List visible defects on the item only (not the background, reflections or dust on the lens):
scratch, dent, stain, tear, crack, missing_part, wear, other.
Return JSON: {{"defects": [{{"frame": <frame index>, "kind": <one of the kinds>,
"label": <short buyer-friendly label, e.g. "Scratch on left side">,
"box": [x0, y0, x1, y1] (fractions 0..1 of the frame width/height), "confidence": 0..1}}]}}.
Report each physical defect once, in the frame where it is clearest. Return {{"defects": []}} if none."""


def _rules(s) -> ScanRules:
    return ScanRules(min_frames=s.scan_min_frames, max_frames=s.scan_max_frames,
                     min_sharp_frames=s.scan_min_sharp_frames, max_frame_bytes=s.scan_max_frame_bytes)


def _refs(job, *names: str) -> dict[str, str]:
    a = job.artifacts
    table = {"manifest": a.get("scan_manifest"), "masks": a.get("masks_prefix"), "cameras": a.get("cameras"),
             "splat": a.get("splat"), "splat_ply": a.get("splat_ply"), "mesh": a.get("mesh")}
    return {n: table[n] for n in names if table.get(n)}


# ── scan_ingest ──────────────────────────────────────────────────────────────


async def scan_ingest(ctx: StageContext) -> None:
    """Validate scan.json against the uploaded frames, sniff + malware-scan every frame,
    moderate a sample, and write a cleaned manifest the GPU tasks read."""
    from .pipeline import _scan  # shared malware-scan helper

    d, job, s = ctx.deps, ctx.job, ctx.deps.settings
    scan = await d.live_scans.get(job.artifacts.get("scan_id", ""))
    if scan is None:
        raise InvalidInput("This scan no longer exists")
    info = await d.storage.stat(scan.manifest_key)
    if info is None or info.size > MAX_MANIFEST_BYTES:
        raise InvalidInput("Scan details are missing or too large")
    try:
        raw = json.loads(await d.storage.get(scan.manifest_key))
    except (UnicodeDecodeError, json.JSONDecodeError) as e:
        raise InvalidInput("Scan details are unreadable") from e
    blobs = {posixpath.basename(b.key): (b.size, b.content_type) for b in await d.storage.list(scan.storage_prefix)}
    check = validate_manifest(raw, scan, blobs, _rules(s))

    sem = asyncio.Semaphore(s.scan_ingest_concurrency)

    async def verify(key: str) -> None:
        async with sem:
            data = await d.storage.get(key)
            if sniff(data) not in ("image/jpeg", "image/webp"):
                raise InvalidInput("Scan frames must be JPEG or WebP")
            await _scan(ctx, data, key)

    await asyncio.gather(*(verify(f.key) for f in check.frames))

    sample = [f.key for f in sample_evenly(check.frames, s.scan_moderation_frames)]
    res = await ctx.call(Capability.CONTENT_MODERATION, input_keys=sample, strategy="cheapest", units=len(sample),
                         payload={"prompt": SCAN_MODERATION_PROMPT, "json": True})
    verdict = res.output.get("json") or {}
    if verdict.get("safe") is not True:
        await d.audit.record("system", "moderation_rejected", job.product_id, "blocked",
                             {"labels": verdict.get("labels", []), "scan_id": scan.scan_id})
        raise UnsafeContent("This scan can't be used under marketplace rules",
                            details={"labels": verdict.get("labels", [])})

    cleaned = {
        "version": 1, "scanId": scan.scan_id, "mode": check.mode, "partKind": scan.part_kind.value,
        "framesUri": d.storage.uri(scan.storage_prefix),
        "frames": [{"file": f.file, "t": f.t, "intrinsics": f.intrinsics, "pose": f.pose} for f in check.frames],
        "hasPoses": check.has_poses,
    }
    manifest_key = f"{ctx.work}/manifest.json"
    await d.storage.put(manifest_key, json.dumps(cleaned).encode(), "application/json")
    keyframes = sample_evenly(check.frames, s.scan_defect_frames)
    job.artifacts.update({
        "scan_manifest": manifest_key,
        "scan_mode": check.mode,
        "has_poses": check.has_poses,
        "frame_count": len(check.frames),
        "scan_check": check.summary(),
        "scan_tips": check.tips,
        "keyframes": [f.key for f in keyframes],
        "keyframe_files": [f.file for f in keyframes],
        # validate (AI review vs renders) and export (thumbnail fallback) look at these
        "usable_images": [f.key for f in sample_evenly(check.frames, 4)],
    })
    rev = scan.revision
    scan.frame_count, scan.duration_s, scan.device = len(check.frames), check.duration_s, check.device
    scan.has_poses, scan.mode = check.has_poses, check.mode
    await d.live_scans.save(scan, rev)


# ── GPU stages ───────────────────────────────────────────────────────────────


async def scan_masks(ctx: StageContext) -> None:
    job = ctx.job
    # Interior ("room") scans look out at the whole space: nothing to cut out.
    if job.artifacts.get("scan_mode") == "room" or not ctx.optional(Capability.SCAN_MASKS):
        job.skipped_stages.append(ctx.stage)
        return
    res = await ctx.call(Capability.SCAN_MASKS, output=True, strategy="balanced",
                         payload={"refs": _refs(job, "manifest")})
    masks = res.output_keys.get("masks") or []
    if not masks:
        raise ProviderError("Background cut-out returned no masks", retryable=True)
    job.artifacts["masks_prefix"] = posixpath.dirname(masks[0]) + "/"
    job.artifacts["mask_count"] = len(masks)


async def scan_poses(ctx: StageContext) -> None:
    """Camera path only (iterations = 0): COLMAP/GLOMAP, MapAnything (Apache) fallback on the server."""
    job = ctx.job
    res = await ctx.call(Capability.SCAN_RECONSTRUCT, output=True, strategy="best_quality",
                         payload={"mode": job.artifacts.get("scan_mode", "object"), "iterations": 0,
                                  "use_poses": bool(job.artifacts.get("has_poses")),
                                  "refs": _refs(job, "manifest", "masks")})
    cameras = res.output_keys.get("cameras")
    if not cameras:
        raise ProviderError("Camera tracking returned no cameras", retryable=True)
    registered = int(res.output.get("registered", MIN_REGISTERED_FRAMES))
    if registered < MIN_REGISTERED_FRAMES:
        raise InvalidInput("We couldn't follow the camera through this video",
                           details={"tips": ["Move slowly around the item", "Keep the item in the middle",
                                             "Avoid shiny, plain backgrounds"]})
    job.artifacts.update({"cameras": cameras, "registered_frames": registered,
                          "pose_source": res.output.get("pose_source")})


async def scan_splat(ctx: StageContext) -> None:
    job, s = ctx.job, ctx.deps.settings
    res = await ctx.call(Capability.SCAN_RECONSTRUCT, output=True, strategy="best_quality",
                         payload={"mode": job.artifacts.get("scan_mode", "object"),
                                  "iterations": s.scan_splat_iterations, "use_poses": True,
                                  "refs": _refs(job, "manifest", "masks", "cameras")})
    splat = res.output_keys.get("splat")
    if not splat:
        raise ProviderError("Splat training returned no scene", retryable=True)
    job.artifacts.update({"splat": splat, "splat_ply": res.output_keys.get("splat_ply"),
                          "cameras": res.output_keys.get("cameras") or job.artifacts["cameras"]})


async def _scan_mesh_call(ctx: StageContext, step: str, refs: tuple[str, ...], **params: Any):
    res = await ctx.call(Capability.SCAN_MESH, output=True, strategy="best_quality",
                         payload={"step": step, "refs": _refs(ctx.job, *refs), **params})
    key = res.output_keys.get("glb")
    if not key:
        raise ProviderError(f"Mesh step '{step}' returned no model", retryable=True)
    from .pipeline import _assert_glb

    _assert_glb(await ctx.deps.storage.get(key))
    return key, res


async def scan_mesh(ctx: StageContext) -> None:
    key, _ = await _scan_mesh_call(ctx, "geometry", ("manifest", "masks", "cameras", "splat_ply"), voxel_size=0)
    ctx.job.artifacts["mesh"] = key


async def scan_texture(ctx: StageContext) -> None:
    """Projective texturing from the real frames; reports the share of surface no frame saw."""
    job = ctx.job
    key, res = await _scan_mesh_call(ctx, "texture", ("manifest", "masks", "cameras", "mesh"),
                                     texture_size=ctx.deps.settings.scan_texture_size)
    job.artifacts["mesh"] = key
    ratio = res.output.get("not_filmed_ratio")
    job.artifacts["not_filmed_ratio"] = float(ratio) if isinstance(ratio, int | float) else None


async def scan_fill(ctx: StageContext) -> None:
    job, s = ctx.job, ctx.deps.settings
    ratio = job.artifacts.get("not_filmed_ratio")
    if ratio is None or ratio < s.scan_fill_threshold or not ctx.optional(Capability.SCAN_MESH):
        job.skipped_stages.append(ctx.stage)
        return
    key, res = await _scan_mesh_call(ctx, "fill", ("manifest", "cameras", "mesh"))
    job.artifacts["mesh"] = key
    job.artifacts["gap_filled"] = True
    after = res.output.get("not_filmed_ratio")  # filled surface still counts as "not filmed"
    if isinstance(after, int | float):
        job.artifacts["not_filmed_ratio"] = float(after)


# ── scan_defects ─────────────────────────────────────────────────────────────


async def scan_defects(ctx: StageContext) -> None:
    """Vision model finds defects on keyframes; box centres are projected onto the mesh; a crop
    of the real frame becomes the pin's photo. Saved later as `confirmed: false`."""
    d, job, s = ctx.deps, ctx.job, ctx.deps.settings
    product = await d.catalog.get(job.product_id)
    if (product and product.condition_grade == "new") or not ctx.optional(Capability.DEFECT_DETECTION):
        job.skipped_stages.append(ctx.stage)
        job.artifacts["defect_candidates"] = []
        return
    keyframes: list[str] = job.artifacts.get("keyframes") or []
    files: list[str] = job.artifacts.get("keyframe_files") or []
    try:
        res = await ctx.call(Capability.DEFECT_DETECTION, input_keys=keyframes, strategy="best_quality",
                             units=len(keyframes),
                             payload={"prompt": DEFECT_PROMPT.format(last=len(keyframes) - 1), "json": True,
                                      "max_output_tokens": 2048})
    except (ProviderError, NoProviderAvailable):
        log.warning("defect detection unavailable; scan continues without AI defects",
                    extra={"job_id": job.job_id})
        job.artifacts["defect_candidates"] = []
        return
    boxes = parse_defect_boxes(res.output.get("json"), len(keyframes), min_confidence=s.scan_defect_min_confidence)
    if not boxes:
        job.artifacts["defect_candidates"] = []
        return
    points = [{"frame": files[b.frame], "x": b.center[0], "y": b.center[1]} for b in boxes]
    hits = await _project(ctx, points)
    candidates = []
    for b, hit in zip(boxes, hits, strict=True):
        if not hit:
            continue  # the box centre isn't on the item (background) → no pin
        crop_key = await _crop(ctx, keyframes[b.frame], b.box, len(candidates))
        candidates.append({"kind": b.kind, "label": b.label, "confidence": b.confidence,
                           "position": hit["position"], "normal": hit["normal"], "crop": crop_key,
                           "frame": files[b.frame], "box": list(b.box)})
    job.artifacts["defect_candidates"] = candidates


async def _project(ctx: StageContext, points: list[dict[str, Any]]) -> list[dict | None]:
    d, job = ctx.deps, ctx.job
    if ctx.optional(Capability.PROJECT_POINTS):
        res = await ctx.call(Capability.PROJECT_POINTS, output=True, strategy="fastest",
                             payload={"points": points, "refs": _refs(job, "cameras", "mesh")})
        hits = res.output.get("hits")
        if isinstance(hits, list) and len(hits) == len(points):
            return [h if isinstance(h, dict) and "position" in h else None for h in hits]
        raise ProviderError("Point projection returned a malformed answer", retryable=True)
    # No GPU server for it: small meshes can be ray-cast here (same maths as the server).
    try:
        tris = glb_triangles(Glb.parse(await d.storage.get(job.artifacts["mesh"])), PYTHON_RAYCAST_MAX_TRIANGLES)
    except InvalidInput:
        return [None] * len(points)
    cams = {c["file"]: c for c in json.loads(await d.storage.get(job.artifacts["cameras"]))["frames"]}
    out: list[dict | None] = []
    for p in points:
        cam = cams.get(p["frame"])
        hit = cast_ray(*camera_ray(cam, p["x"], p["y"]), tris) if cam else None
        out.append({"position": list(hit[0]), "normal": list(hit[1])} if hit else None)
    return out


async def _crop(ctx: StageContext, frame_key: str, box, index: int) -> str:
    from PIL import Image

    data = await ctx.deps.storage.get(frame_key)

    def work() -> bytes:
        with Image.open(io.BytesIO(data)) as im:
            im = im.convert("RGB")
            crop = im.crop(crop_rect(box, im.width, im.height))
            crop.thumbnail((1024, 1024))
            buf = io.BytesIO()
            crop.save(buf, format="WEBP", quality=85)
            return buf.getvalue()

    key = f"{ctx.work}/defect_{index:02d}.webp"
    await ctx.deps.storage.put(key, await asyncio.to_thread(work), "image/webp")
    return key


# ── finalize (scan part) ─────────────────────────────────────────────────────


async def publish_scan_part(ctx: StageContext, version: ModelVersion) -> bool:
    """Called by finalize for JobKind.SCAN after the new version is saved. When the quality check
    passed, the part goes live at once: products/{id}.scanParts (+ model3dUrl for "main"),
    AI defects as confirmed: false, modelSource "scan", then the 3D library hook.
    Returns True when published."""
    d, job = ctx.deps, ctx.job
    pid, part_id = job.product_id, job.part_id
    scan = await d.live_scans.get(job.artifacts.get("scan_id", ""))
    if not (version.quality and version.quality.passed):
        await _scan_status(d, scan, ScanStatus.READY)
        return False

    glb_url, usdz_url = await shop_model_urls(d, version)
    splat = version.asset(AssetKind.SPLAT, rendered=False)
    poster = version.asset(AssetKind.THUMBNAIL, rendered=False)
    part = scan_part_entry(
        part_id=part_id, kind=job.artifacts.get("part_kind", "exterior"), label=job.artifacts.get("part_label", ""),
        glb_url=glb_url, usdz_url=usdz_url, splat_url=await d.storage.public_url(splat.key) if splat else None,
        poster_url=await d.storage.public_url(poster.key) if poster else None,
        not_filmed_ratio=job.artifacts.get("not_filmed_ratio"))
    defects = []
    for cand in job.artifacts.get("defect_candidates") or []:
        crop = await promote(d, pid, cand["crop"], AssetKind.PREVIEW, ext="webp", content_type="image/webp")
        box = DefectBox(frame=0, kind=cand["kind"], label=cand["label"], box=tuple(cand["box"]),
                        confidence=cand["confidence"])
        defects.append(ai_defect(box, part_id=part_id, photo_url=await d.storage.public_url(crop.key),
                                 position=tuple(cand["position"]), normal=tuple(cand["normal"])))

    for _ in range(5):  # mark published (optimistic concurrency, like EditorService.publish)
        model = await d.models.get(pid, part_id)
        if model is None:
            return False
        previous_id = model.published_version_id
        version.status, version.published_at = VersionStatus.PUBLISHED, d.now()
        await d.versions.save(version)
        model.previous_published_version_id = previous_id
        model.published_version_id = model.draft_version_id = version.version_id
        model.published_url = glb_url
        model.status = ModelStatus.PUBLISHED
        try:
            await d.models.save(model, model.revision)
            break
        except Conflict:
            continue
    else:
        return False
    if previous_id and previous_id != version.version_id:
        prev = await d.versions.get(pid, previous_id, part_id=part_id)
        if prev:
            prev.status = VersionStatus.ARCHIVED
            await d.versions.save(prev)

    await d.catalog.apply_scan_result(pid, part=part, defects=defects, version_id=version.version_id)
    job.artifacts["published_part"] = part
    job.artifacts["defects_written"] = len(defects)

    # ── 3D library (workstream F: application/library.py) ──────────────────
    # The library applies the entry rule (consents.shareScans, condition new/unset, quality passed)
    # and owns three_d_library. Default is a no-op until that module is wired in (container.py).
    product = await d.catalog.get(pid)
    try:
        asset_id = await d.library.on_scan_finalized(ScanFinalized(
            product_id=pid, seller_id=job.seller_id, part_id=part_id, part_kind=part["kind"],
            version_id=version.version_id, quality_passed=True, quality_score=version.quality.score,
            condition_grade=product.condition_grade if product else None, part=part,
            title=product.title if product else "", category=product.category if product else None,
            keyframe_keys=tuple(job.artifacts.get("keyframes", [])[:4])))
    except Exception:  # noqa: BLE001 — the seller's model is live; the library entry can be redone
        log.exception("library hook failed", extra={"job_id": job.job_id})
        asset_id = None
    if asset_id:
        part["libraryAssetId"] = asset_id
        await d.catalog.apply_scan_result(pid, part=part, defects=defects, version_id=version.version_id)
    await d.audit.record(job.seller_id, "scan.publish", pid,
                         details={"part_id": part_id, "version": version.version_id, "defects": len(defects)})
    await _scan_status(d, scan, ScanStatus.READY)
    return True


async def _scan_status(d, scan, status: ScanStatus) -> None:
    if scan is None or scan.status == status:
        return
    rev = scan.revision
    scan.status = status
    try:
        await d.live_scans.save(scan, rev)
    except Conflict:
        pass


async def promote_splat(ctx: StageContext) -> list:
    """Content-addressed copy of the .spz for the Inspect viewer (immutable, CDN-cacheable)."""
    key = ctx.job.artifacts.get("splat")
    if not key:
        return []
    data = await ctx.deps.storage.get(key)
    return [await put_asset(ctx.deps, ctx.job.product_id, data, AssetKind.SPLAT, ext="spz",
                            content_type="application/octet-stream")]
