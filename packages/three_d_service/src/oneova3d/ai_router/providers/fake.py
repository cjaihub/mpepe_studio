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
