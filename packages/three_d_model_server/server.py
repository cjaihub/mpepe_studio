"""Oneova self-hosted 3D model server (GPU).

Runs open-source, permissively licensed models in Oneova's own Google Cloud project:
  * image_to_3d          — TripoSR (MIT); TRELLIS.2 / TRELLIS (MIT) only when OVA3D_TRELLIS_ENABLED=1,
                           and only through oneova_raster (no nvdiffrast — NVIDIA research-only licence)
  * scan_masks, scan_reconstruct, scan_mesh, project_points — live scan (scan/tasks.py, `scan` image)
  * mesh_repair          — trimesh + pymeshlab cleanup (hole filling, manifold repair, normals)
  * texture_enhancement  — Real-ESRGAN (BSD-3) upscale of baked base-colour textures
  * preview_render       — pyrender offscreen turntable renders + thumbnail

Deploy as a Vertex AI endpoint (custom container: AIP_HTTP_PORT / AIP_PREDICT_ROUTE) or as a
Cloud Run GPU service. No third-party 3D SaaS is called; weights are baked into the image
from the official open-source releases.

Contract (shared with oneova3d.ai_router.providers.self_hosted):
  POST /v1/tasks  {"task", "inputs": [gs://...], "output_uri": gs://..., "params": {...}}
  → {"outputs": {name: relative path | [paths]}, "gpu_seconds": float, "metrics": {...}, "result": {...}}
Scan tasks take named inputs in params.refs ({name: gs://…}) and put inline JSON in "result".
"""

from __future__ import annotations

import io
import os
import tempfile
import threading
import time
from pathlib import Path
from typing import Any

from fastapi import FastAPI, HTTPException
from google.cloud import storage
from pydantic import BaseModel, Field

MODEL = os.environ.get("OVA3D_MODEL", "triposr")  # triposr | trellis2 | trellis | meshtools | scan
TRELLIS_ENABLED = os.environ.get("OVA3D_TRELLIS_ENABLED", "0") == "1"  # default off (licence review)
app = FastAPI(title="oneova-3d-model-server")
_gcs = storage.Client()
_lock = threading.Lock()  # one GPU job at a time per replica; scale with replicas
_pipeline: Any = None


class TaskRequest(BaseModel):
    task: str
    inputs: list[str] = Field(max_length=24)
    output_uri: str
    params: dict[str, Any] = Field(default_factory=dict)
    # Async mode: {"url", "job_id", "stage", "capability"}. The server answers 202 {"task_id"} at once
    # and POSTs the signed result to url (POST /api/v1/webhooks/ai) when done.
    callback: dict[str, str] | None = None


def _post_callback(cb: dict[str, str], task_id: str, result: dict[str, Any]) -> None:
    import hashlib
    import hmac
    import json
    import urllib.request

    body = json.dumps({"job_id": cb["job_id"], "stage": cb["stage"], "capability": cb["capability"],
                       "task_id": task_id, **result}).encode()
    ts = str(int(time.time()))
    secret = os.environ["OVA3D_AI_WEBHOOK_SECRET"].encode()
    sig = "sha256=" + hmac.new(secret, ts.encode() + b"." + body, hashlib.sha256).hexdigest()
    req = urllib.request.Request(cb["url"], data=body, method="POST", headers={
        "Content-Type": "application/json", "X-Oneova-Timestamp": ts, "X-Oneova-Signature": sig})
    for attempt in range(5):
        try:
            with urllib.request.urlopen(req, timeout=30):  # noqa: S310 — URL comes from Oneova's own config
                return
        except Exception:  # noqa: BLE001
            time.sleep(2 ** attempt)


def _split(uri: str) -> tuple[str, str]:
    if not uri.startswith("gs://"):
        raise HTTPException(400, "inputs must be gs:// URIs")
    bucket, _, key = uri[5:].partition("/")
    allowed = os.environ.get("OVA3D_ALLOWED_BUCKET")
    if allowed and bucket != allowed:
        raise HTTPException(403, "bucket not allowed")
    return bucket, key


def _download(uri: str) -> bytes:
    bucket, key = _split(uri)
    return _gcs.bucket(bucket).blob(key).download_as_bytes()


def _upload(output_uri: str, name: str, data: bytes, content_type: str) -> str:
    bucket, prefix = _split(output_uri.rstrip("/") + "/" + name)
    _gcs.bucket(bucket).blob(prefix).upload_from_string(data, content_type=content_type)
    return name


def _require_trellis() -> None:
    if not TRELLIS_ENABLED:
        raise HTTPException(400, "TRELLIS is disabled on this server (OVA3D_TRELLIS_ENABLED)")
    import oneova_raster

    oneova_raster.install()  # MIT `nvdiffrast.torch` shim, before any TRELLIS import


def _load(model: str = MODEL) -> Any:
    global _pipeline
    if _pipeline is not None or model in ("meshtools", "scan"):
        return _pipeline
    if model == "trellis":
        # TRELLIS v1: its to_glb also renders through diff_gaussian_rasterization (Inria licence,
        # non-commercial) — keep disabled in production; prefer trellis2.
        _require_trellis()
        from trellis.pipelines import TrellisImageTo3DPipeline  # baked into the image

        _pipeline = TrellisImageTo3DPipeline.from_pretrained(os.environ.get("TRELLIS_WEIGHTS", "/models/trellis"))
        _pipeline.cuda()
    elif model == "triposr":
        from tsr.system import TSR

        _pipeline = TSR.from_pretrained(os.environ.get("TRIPOSR_WEIGHTS", "/models/triposr"),
                                        config_name="config.yaml", weight_name="model.ckpt")
        _pipeline.to("cuda")
    return _pipeline


def image_to_3d(req: TaskRequest) -> dict[str, Any]:
    from PIL import Image

    images = [Image.open(io.BytesIO(_download(u))).convert("RGBA") for u in req.inputs[:8]]
    model = str(req.params.get("model") or MODEL)
    if model == "trellis2":
        _require_trellis()
        from scan.fill import trellis2_glb  # TRELLIS.2 through oneova_raster

        data = trellis2_glb(images[0], int(req.params.get("texture_size", 2048)))
        return {"glb": _upload(req.output_uri, "model.glb", data, "model/gltf-binary")}
    if model != MODEL:
        raise HTTPException(400, f"this server runs {MODEL}, not {model}")
    pipe = _load()
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "model.glb"
        if MODEL == "trellis":
            from trellis.utils import postprocessing_utils

            result = (pipe.run_multi_image(images, seed=int(req.params.get("seed", 1)))
                      if len(images) > 1 else pipe.run(images[0], seed=int(req.params.get("seed", 1))))
            glb = postprocessing_utils.to_glb(result["gaussian"][0], result["mesh"][0], simplify=0.9,
                                              texture_size=int(req.params.get("texture_size", 2048)))
            glb.export(out)
        else:
            import torch
            from tsr.utils import remove_background, resize_foreground

            img = resize_foreground(remove_background(images[0]), 0.85)
            with torch.no_grad():
                codes = pipe([img], device="cuda")
            mesh = pipe.extract_mesh(codes, has_vertex_color=True, resolution=256)[0]
            mesh.export(out)
        return {"glb": _upload(req.output_uri, "model.glb", out.read_bytes(), "model/gltf-binary")}


def mesh_repair(req: TaskRequest) -> dict[str, Any]:
    import trimesh

    scene = trimesh.load(io.BytesIO(_download(req.inputs[0])), file_type="glb", force="scene")
    for geom in scene.geometry.values():
        geom.merge_vertices()
        geom.update_faces(geom.nondegenerate_faces())
        geom.update_faces(geom.unique_faces())
        geom.remove_unreferenced_vertices()
        trimesh.repair.fill_holes(geom)
        trimesh.repair.fix_normals(geom)
    data = scene.export(file_type="glb")
    return {"glb": _upload(req.output_uri, "repaired.glb", data, "model/gltf-binary")}


def texture_enhancement(req: TaskRequest) -> dict[str, Any]:
    # Upscales embedded base-colour textures (Real-ESRGAN x2) when they are below the target size.
    import trimesh

    scene = trimesh.load(io.BytesIO(_download(req.inputs[0])), file_type="glb", force="scene")
    target = int(req.params.get("texture_size", 2048))
    from realesrgan_ncnn_py import Realesrgan  # BSD-3 Real-ESRGAN runtime

    upscaler = Realesrgan(gpuid=0, model=0)
    for geom in scene.geometry.values():
        mat = getattr(geom.visual, "material", None)
        img = getattr(mat, "baseColorTexture", None)
        if img is not None and max(img.size) < target:
            mat.baseColorTexture = upscaler.process_pil(img)
    data = scene.export(file_type="glb")
    return {"glb": _upload(req.output_uri, "textured.glb", data, "model/gltf-binary")}


def preview_render(req: TaskRequest) -> dict[str, Any]:
    os.environ.setdefault("PYOPENGL_PLATFORM", "egl")
    import numpy as np
    import pyrender
    import trimesh
    from PIL import Image

    scene_tm = trimesh.load(io.BytesIO(_download(req.inputs[0])), file_type="glb", force="scene")
    scene = pyrender.Scene.from_trimesh_scene(scene_tm, bg_color=[245, 245, 245, 255], ambient_light=[0.4] * 3)
    size = int(req.params.get("size", 1024))
    radius = float(np.linalg.norm(scene_tm.extents)) * 1.4 or 1.0
    center = scene_tm.centroid
    renderer = pyrender.OffscreenRenderer(size, size)
    cam = pyrender.PerspectiveCamera(yfov=np.pi / 6)
    light = pyrender.DirectionalLight(intensity=3.0)
    previews = []
    for i, angle in enumerate(np.linspace(0, 2 * np.pi, int(req.params.get("views", 3)), endpoint=False)):
        eye = center + radius * np.array([np.sin(angle), 0.35, np.cos(angle)])
        pose = trimesh.transformations.translation_matrix(eye) @ _look_at(eye, center)
        cn, ln = scene.add(cam, pose=pose), scene.add(light, pose=pose)
        color, _ = renderer.render(scene)
        scene.remove_node(cn)
        scene.remove_node(ln)
        buf = io.BytesIO()
        Image.fromarray(color).save(buf, format="PNG")
        previews.append(_upload(req.output_uri, f"preview{i}.png", buf.getvalue(), "image/png"))
        if i == 0:
            thumb = Image.fromarray(color)
            thumb.thumbnail((512, 512))
            tb = io.BytesIO()
            thumb.save(tb, format="WEBP", quality=82)
            thumb_name = _upload(req.output_uri, "thumbnail.webp", tb.getvalue(), "image/webp")
    renderer.delete()
    return {"previews": previews, "thumbnail": thumb_name}


def _look_at(eye, target):
    import numpy as np

    f = target - eye
    f = f / np.linalg.norm(f)
    r = np.cross(f, [0, 1, 0])
    r = r / (np.linalg.norm(r) or 1)
    u = np.cross(r, f)
    m = np.eye(4)
    m[:3, :3] = np.stack([r, u, -f], axis=1)
    return m


TASKS = {"image_to_3d": image_to_3d, "mesh_repair": mesh_repair, "texture_enhancement": texture_enhancement,
         "preview_render": preview_render}
SCAN_TASKS = {"scan_masks", "scan_reconstruct", "scan_mesh", "project_points"}


def _scan_task(req: TaskRequest) -> tuple[dict[str, Any], dict[str, Any]]:
    from scan.tasks import TASKS as SCAN, Io

    refs = req.params.get("refs") or {}
    for uri in refs.values():
        _split(uri)  # same bucket allow-list as inputs
    return SCAN[req.task](Io(download=_download, upload=_upload), req.output_uri, req.params)


@app.get("/healthz")
def healthz() -> dict:
    return {"ok": True, "model": MODEL}


def _execute(req: TaskRequest) -> dict:
    started = time.perf_counter()
    result: dict[str, Any] = {}
    with _lock:
        if req.task in SCAN_TASKS:
            outputs, result = _scan_task(req)
        else:
            outputs = TASKS[req.task](req)
    return {"outputs": outputs, "result": result, "gpu_seconds": round(time.perf_counter() - started, 2),
            "metrics": {"model": MODEL}}


def _execute_async(req: TaskRequest, task_id: str) -> None:
    try:
        result = {"status": "succeeded", **_execute(req)}
    except Exception as e:  # noqa: BLE001 — reported to the pipeline, which retries or fails the job
        result = {"status": "failed", "error": f"{type(e).__name__}: {e}"[:900]}
    _post_callback(req.callback, task_id, result)


@app.post(os.environ.get("AIP_PREDICT_ROUTE", "/v1/tasks"))
@app.post("/v1/tasks")
def run_task(req: TaskRequest):
    if req.task not in TASKS and req.task not in SCAN_TASKS:
        raise HTTPException(400, f"unsupported task {req.task}")
    if req.callback and os.environ.get("OVA3D_AI_WEBHOOK_SECRET"):
        import uuid

        from fastapi.responses import JSONResponse

        task_id = uuid.uuid4().hex
        threading.Thread(target=_execute_async, args=(req, task_id), daemon=True).start()
        return JSONResponse({"task_id": task_id}, status_code=202)
    return _execute(req)
