"""Deterministic provider for local development and tests.

It produces real, valid artifacts (a box GLB, PNG previews) so the whole
pipeline can run end to end without GPUs. Production config refuses it.
"""

from __future__ import annotations

import asyncio
import io

from ...domain.errors import AwaitingCallback, ProviderError
from ...domain.glb import make_box_glb
from ..base import AIRequest, AIResult, Capability, Provider, register_adapter


def tiny_png(color: tuple[int, int, int] = (200, 200, 200), size: int = 64) -> bytes:
    from PIL import Image

    buf = io.BytesIO()
    Image.new("RGB", (size, size), color).save(buf, format="PNG")
    return buf.getvalue()


def _task_answer(req: AIRequest) -> dict:
    """Schema-shaped answers for the /ai/* tasks (config `bad_output: true` returns junk)."""
    task = req.payload.get("task")
    prompt = req.payload.get("prompt", "")
    if task == "analyze":
        return {"category": "Home & Kitchen", "attributes": {"shape": "box"}, "materials": ["wood"],
                "colors": ["brown"], "condition": "new", "quality_issues": [], "suggested_title": "Wooden box"}
    if task == "description":
        return {"title": "Handmade wooden box", "description": "A sturdy handmade wooden box.",
                "bullet_points": ["Solid wood", "Hand finished"]}
    if task == "category":
        import json as _json
        import re

        m = re.search(r"from this list: (\[.*?\])", prompt)
        allowed = _json.loads(m.group(1)) if m else ["Home & Kitchen"]
        return {"category": allowed[0], "confidence": 0.82, "alternatives": allowed[1:3]}
    if task == "tags":
        return {"tags": ["Wooden Box", "storage", "handmade", "storage", "gift"]}
    if task == "translate":
        import re

        langs = re.findall(r"\b([a-z]{2}(?:-[A-Z]{2})?)\b", prompt.split("into", 1)[-1].split(".", 1)[0])
        return {"translations": {lang: {"title": f"[{lang}] title", "description": f"[{lang}] text"}
                                 for lang in langs}}
    return {"text": prompt[:60]}


def _ring_cameras(files: list[str]) -> dict:
    """Cameras on a 0.8 m circle around the origin, slightly above, all looking at the item."""
    import math

    from ...domain.scan import look_at_camera

    frames = []
    for i, name in enumerate(files):
        a = 2 * math.pi * i / max(1, len(files))
        frames.append(look_at_camera((0.8 * math.sin(a), 0.15, 0.8 * math.cos(a)), (0.0, 0.0, 0.0), file=name))
    return {"version": 1, "convention": "opencv", "axes": "gltf", "frames": frames}


@register_adapter("fake")
class FakeProvider(Provider):
    """config: fail_times (int), retryable (bool), latency_ms (int), unsafe (bool), quality_score (float)."""

    def __init__(self, spec, ctx):
        super().__init__(spec, ctx)
        self.calls: list[AIRequest] = []
        self._failures_left = int(spec.config.get("fail_times", 0))
        self._async_tasks = 0
        self.pending_tasks: list[dict] = []

    async def invoke(self, req: AIRequest) -> AIResult:
        self.calls.append(req)
        if self.spec.config.get("latency_ms"):
            await asyncio.sleep(self.spec.config["latency_ms"] / 1000)
        if self.spec.config.get("bad_output") and req.payload.get("task"):
            return AIResult(provider_id=self.id, output={"json": {"nonsense": True}}, cost_usd=0.0)
        if req.capability.value in self.spec.config.get("async_capabilities", []) and req.callback:
            self._async_tasks += 1
            task_id = f"task-{self._async_tasks}"
            self.pending_tasks.append({**req.callback, "task_id": task_id, "output_prefix": req.output_prefix})
            if req.capability == Capability.IMAGE_TO_3D:
                await self.ctx.storage.put(f"{req.output_prefix}/model.glb", make_box_glb((0.3, 0.2, 0.1)),
                                           "model/gltf-binary")
            raise AwaitingCallback(task_id, self.id)
        if self._failures_left > 0:
            self._failures_left -= 1
            raise ProviderError(f"{self.id} injected failure", retryable=self.spec.config.get("retryable", True))
        out: dict = {}
        keys: dict = {}
        storage = self.ctx.storage
        prefix = (req.output_prefix or "tmp/fake").rstrip("/")
        cap = req.capability
        if cap == Capability.IMAGE_ANALYSIS:
            out["json"] = {
                "category": "generic",
                "usable_images": list(range(len(req.input_keys))),
                "background": "plain",
                "material_hints": ["matte"],
                "issues": [],
                "estimated_dimensions_cm": [10, 10, 10],
            }
        elif cap == Capability.CONTENT_MODERATION:
            unsafe = bool(self.spec.config.get("unsafe"))
            out["json"] = {"safe": not unsafe, "labels": ["weapon"] if unsafe else []}
        elif cap == Capability.QUALITY_VERIFICATION:
            out["json"] = {"score": float(self.spec.config.get("quality_score", 0.9)),
                           "verdict": "Shape and texture match the photos.", "tips": []}
        elif cap in (Capability.PRODUCT_UNDERSTANDING, Capability.DESCRIPTION_GENERATION, Capability.TRANSLATION):
            out["text"] = f"[{cap.value}] {req.payload.get('prompt', '')[:60]}"
            out["json"] = _task_answer(req) if req.payload.get("json") else None
        elif cap == Capability.IMAGE_TO_3D:
            key = f"{prefix}/model.glb"
            await storage.put(key, make_box_glb((0.3, 0.2, 0.1)), "model/gltf-binary")
            keys["glb"] = key
        elif cap in (Capability.MESH_REPAIR, Capability.TEXTURE_ENHANCEMENT):
            data = await storage.get(req.input_keys[0])
            key = f"{prefix}/{cap.value}.glb"
            await storage.put(key, data, "model/gltf-binary")
            keys["glb"] = key
        elif cap == Capability.MESH_OPTIMIZATION:
            data = await storage.get(req.input_keys[0])
            lods = []
            for i, _ in enumerate(req.payload.get("lod_ratios", [1.0, 0.5, 0.2])):
                key = f"{prefix}/lod{i}.glb"
                await storage.put(key, data, "model/gltf-binary")
                lods.append(key)
            keys["lods"] = lods
        elif cap == Capability.FORMAT_CONVERSION:
            key = f"{prefix}/model.usdz"
            await storage.put(key, b"PK\x03\x04fake-usdz", "model/vnd.usdz+zip")
            keys["usdz"] = key
        elif cap in (Capability.SCAN_MASKS, Capability.SCAN_RECONSTRUCT, Capability.SCAN_MESH,
                     Capability.PROJECT_POINTS, Capability.DEFECT_DETECTION):
            out, keys = await self._scan(req, prefix)
        elif cap == Capability.PREVIEW_RENDER:
            previews = []
            for i, color in enumerate([(220, 220, 220), (200, 210, 230), (230, 210, 200)]):
                key = f"{prefix}/preview{i}.png"
                await storage.put(key, tiny_png(color, 256), "image/png")
                previews.append(key)
            thumb = f"{prefix}/thumb.png"
            await storage.put(thumb, tiny_png((220, 220, 220), 128), "image/png")
            keys = {"previews": previews, "thumbnail": thumb}
        return AIResult(provider_id=self.id, output=out, output_keys=keys, cost_usd=self.estimate_cost(req))

    async def _scan(self, req: AIRequest, prefix: str) -> tuple[dict, dict]:
        """Live-scan tasks with real, small artifacts (cameras.json, box mesh, ray-cast hits)."""
        import json

        from ...domain.glb import Glb
        from ...domain.scan import camera_ray, cast_ray, glb_triangles

        storage, cfg, cap = self.ctx.storage, self.spec.config, req.capability
        refs = req.payload.get("refs") or {}
        if cap == Capability.DEFECT_DETECTION:
            found = cfg.get("defects", [{"frame": 0, "kind": "scratch", "label": "Scratch on the front",
                                         "box": [0.46, 0.46, 0.54, 0.54], "confidence": 0.91}])
            return {"json": {"defects": found}, "text": ""}, {}
        if cap == Capability.SCAN_MASKS:
            manifest = json.loads(await storage.get(refs["manifest"]))
            masks = []
            for f in manifest["frames"][:2]:
                key = f"{prefix}/masks/{f['file'].rsplit('.', 1)[0]}.png"
                await storage.put(key, tiny_png((255, 255, 255), 32), "image/png")
                masks.append(key)
            return {}, {"masks": masks}
        if cap == Capability.SCAN_RECONSTRUCT:
            if int(req.payload.get("iterations", 0)) == 0:
                manifest = json.loads(await storage.get(refs["manifest"]))
                key = f"{prefix}/cameras.json"
                cams = _ring_cameras([f["file"] for f in manifest["frames"]])
                await storage.put(key, json.dumps(cams).encode(), "application/json")
                return {"registered": len(cams["frames"]), "coverage": 0.92}, {"cameras": key}
            spz, ply = f"{prefix}/scene.spz", f"{prefix}/scene.ply"
            await storage.put(spz, b"NGSP-fake-splat", "application/octet-stream")
            await storage.put(ply, b"ply\nformat binary_little_endian 1.0\nend_header\n", "application/octet-stream")
            return {"gaussians": 1}, {"splat": spz, "splat_ply": ply}
        if cap == Capability.SCAN_MESH:
            step = req.payload.get("step", "geometry")
            if step == "geometry":
                key = f"{prefix}/mesh.glb"
                await storage.put(key, make_box_glb((0.3, 0.2, 0.1)), "model/gltf-binary")
                return {}, {"glb": key}
            key = f"{prefix}/{step}.glb"
            await storage.put(key, await storage.get(refs["mesh"]), "model/gltf-binary")
            ratio = float(cfg.get("not_filmed_ratio", 0.08)) if step == "texture" else float(
                cfg.get("not_filmed_after_fill", cfg.get("not_filmed_ratio", 0.08)))
            return {"not_filmed_ratio": ratio}, {"glb": key}
        # PROJECT_POINTS: real ray casting against the mesh with the synthetic cameras
        cams = json.loads(await storage.get(refs["cameras"]))["frames"]
        by_file = {c["file"]: c for c in cams}
        tris = glb_triangles(Glb.parse(await storage.get(refs["mesh"])))
        hits = []
        for pt in req.payload.get("points", []):
            cam = by_file.get(pt.get("frame"))
            hit = cam and cast_ray(*camera_ray(cam, float(pt["x"]), float(pt["y"])), tris)
            hits.append({"position": list(hit[0]), "normal": list(hit[1])} if hit else None)
        return {"hits": hits}, {}
