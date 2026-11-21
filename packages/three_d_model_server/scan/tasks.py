"""Live-scan GPU tasks: scan_masks, scan_reconstruct, scan_mesh, project_points.

STATUS: written against the upstream APIs (READMEs/docs read 2026-11-21) but NOT RUN ON A GPU YET.
Licences (contract §Licenses): BiRefNet MIT · COLMAP (incl. the GLOMAP global mapper) BSD-3 ·
MapAnything code Apache-2.0 with the `facebook/map-anything-apache` checkpoint ONLY · gsplat
Apache-2.0 · Open3D MIT · xatlas MIT · spz MIT · oneova_raster MIT (our nvdiffrast-API stand-in).
Never: Inria gaussian-splatting, 2DGS repo, MASt3R/DUSt3R, VGGT, SuperPoint, nvdiffrast/nvdiffrec.

Wire contract: see server.py. Scan tasks read named inputs from `params.refs` (gs:// URIs) and
answer files in `outputs` plus inline JSON in `result`.
"""

from __future__ import annotations

import io
import json
import logging
import math
import os
import subprocess
import tempfile
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np

from .colmap_text import read_cameras, read_images, read_points
from .geometry import (
    Similarity,
    cameras_json,
    load_cameras,
    normalize_scene,
    not_filmed_ratio,
    pixel_rays,
    pose_from_device,
    umeyama,
)

log = logging.getLogger("ova3d.scan")

MAPANYTHING_MODEL = "facebook/map-anything-apache"  # Apache-2.0 weights; never the CC-BY-NC default
BIREFNET_MODEL = os.environ.get("OVA3D_BIREFNET", "ZhengPeng7/BiRefNet")
MAPANYTHING_MAX_VIEWS = 64
MIN_REGISTERED_SHARE = 0.5


@dataclass
class Io:
    """GCS helpers injected by server.py (keeps this module testable and bucket-checked)."""

    download: Callable[[str], bytes]
    upload: Callable[[str, str, bytes, str], str]  # (output_uri, relative name, data, content type) → name


def _join(uri: str, name: str) -> str:
    return uri.rstrip("/") + "/" + name


def _load_manifest(io_: Io, refs: dict[str, str]) -> dict[str, Any]:
    return json.loads(io_.download(refs["manifest"]))


def _fetch_frames(io_: Io, base_uri: str, names: list[str], dest: Path) -> list[Path]:
    dest.mkdir(parents=True, exist_ok=True)

    def one(name: str) -> Path:
        p = dest / name
        p.write_bytes(io_.download(_join(base_uri, name)))
        return p

    with ThreadPoolExecutor(16) as pool:
        return list(pool.map(one, names))


def _fetch_masks(io_: Io, refs: dict[str, str], names: list[str], dest: Path) -> dict[str, Path]:
    if not refs.get("masks"):
        return {}
    dest.mkdir(parents=True, exist_ok=True)
    out = {}
    for name in names:
        stem = Path(name).stem
        try:
            (dest / f"{stem}.png").write_bytes(io_.download(_join(refs["masks"], f"{stem}.png")))
            out[name] = dest / f"{stem}.png"
        except Exception:  # noqa: BLE001 — a missing mask means "use the whole frame"
            continue
    return out


def _run(cmd: list[str]) -> None:
    log.info("run %s", " ".join(cmd[:2]))
    subprocess.run(cmd, check=True, capture_output=True, text=True, timeout=3600)


# ── scan_masks (BiRefNet, MIT) ───────────────────────────────────────────────

_birefnet: Any = None


def scan_masks(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    import torch
    from PIL import Image
    from torchvision import transforms
    from transformers import AutoModelForImageSegmentation

    global _birefnet
    if _birefnet is None:  # HF model card: AutoModelForImageSegmentation + trust_remote_code
        _birefnet = AutoModelForImageSegmentation.from_pretrained(BIREFNET_MODEL, trust_remote_code=True)
        _birefnet.to("cuda").eval().half()
    tf = transforms.Compose([transforms.Resize((1024, 1024)), transforms.ToTensor(),
                             transforms.Normalize([0.485, 0.456, 0.406], [0.229, 0.224, 0.225])])
    manifest = _load_manifest(io_, params["refs"])
    names = [f["file"] for f in manifest["frames"]]
    masks = []
    with tempfile.TemporaryDirectory() as tmp:
        for path in _fetch_frames(io_, manifest["framesUri"], names, Path(tmp)):
            image = Image.open(path).convert("RGB")
            with torch.no_grad():
                pred = _birefnet(tf(image).unsqueeze(0).to("cuda").half())[-1].sigmoid().float().cpu()[0, 0]
            mask = transforms.ToPILImage()(pred).resize(image.size)
            buf = io.BytesIO()
            mask.save(buf, format="PNG")
            masks.append(io_.upload(output_uri, f"masks/{path.stem}.png", buf.getvalue(), "image/png"))
    return {"masks": masks}, {"frames": len(masks)}


# ── scan_reconstruct: camera path (iterations = 0) ───────────────────────────


def _device_cameras(manifest: dict, sizes: dict[str, tuple[int, int]]) -> list[dict] | None:
    frames = [f for f in manifest["frames"] if f.get("pose") and f.get("intrinsics")]
    if len(frames) < 0.8 * len(manifest["frames"]):
        return None
    out = []
    for f in frames:
        w, h = sizes[f["file"]]
        fx, fy, cx, cy = f["intrinsics"]
        scale = w / (2 * cx) if cx > 0 else 1.0  # intrinsics may be for the sensor size, not the stored frame
        out.append({"file": f["file"], "width": w, "height": h, "K": [fx * scale, fy * scale, cx * scale, cy * scale],
                    "world_from_camera": pose_from_device(f["pose"])})
    return out


def _colmap(images: Path, work: Path) -> tuple[list[dict], np.ndarray, Path] | None:
    """COLMAP features + sequential matching (video order) + global mapper (GLOMAP, merged into
    COLMAP), then undistort to PINHOLE and read the text model. Returns cameras, sparse points
    and the undistorted image folder."""
    db, sparse, undist, txt = work / "db.db", work / "sparse", work / "undist", work / "txt"
    sparse.mkdir(parents=True, exist_ok=True)
    try:
        _run(["colmap", "feature_extractor", "--image_path", str(images), "--database_path", str(db),
              "--ImageReader.single_camera", "1", "--ImageReader.camera_model", "SIMPLE_RADIAL"])
        _run(["colmap", "sequential_matcher", "--database_path", str(db)])
        _run(["colmap", "global_mapper", "--database_path", str(db), "--image_path", str(images),
              "--output_path", str(sparse)])
    except subprocess.CalledProcessError as e:
        log.warning("colmap failed: %s", (e.stderr or "")[-500:])
        return None
    models = sorted((p for p in sparse.iterdir() if p.is_dir()), key=lambda p: -sum(1 for _ in p.iterdir()))
    model = models[0] if models else sparse
    _run(["colmap", "image_undistorter", "--image_path", str(images), "--input_path", str(model),
          "--output_path", str(undist), "--output_type", "COLMAP"])
    txt.mkdir(exist_ok=True)
    _run(["colmap", "model_converter", "--input_path", str(undist / "sparse"), "--output_path", str(txt),
          "--output_type", "TXT"])
    cams, imgs = read_cameras(txt / "cameras.txt"), read_images(txt / "images.txt")
    xyz, _ = read_points(txt / "points3D.txt")
    frames = [{"file": name, "width": cams[cid].width, "height": cams[cid].height, "K": cams[cid].k(),
               "world_from_camera": m} for name, (m, cid) in sorted(imgs.items())]
    return frames, xyz, undist / "images"


_mapanything: Any = None


def _mapanything_cameras(paths: list[Path]) -> tuple[list[dict], np.ndarray]:
    """Feed-forward fallback when SfM can't track the video (plain, shiny or textureless items).
    README: MapAnything.from_pretrained(...).infer(views, ...) → per view camera_poses
    (OpenCV cam2world), intrinsics, pts3d, mask; images are resized by load_images."""
    import torch
    from mapanything.models import MapAnything
    from mapanything.utils.image import load_images
    from PIL import Image

    global _mapanything
    if _mapanything is None:
        _mapanything = MapAnything.from_pretrained(MAPANYTHING_MODEL).to("cuda")
    step = max(1, math.ceil(len(paths) / MAPANYTHING_MAX_VIEWS))
    chosen = paths[::step]
    views = load_images([str(p) for p in chosen])
    preds = _mapanything.infer(views, memory_efficient_inference=True, use_amp=True, amp_dtype="bf16",
                               apply_mask=True, mask_edges=True)
    frames, points = [], []
    for path, pred in zip(chosen, preds, strict=True):
        with Image.open(path) as im:
            w, h = im.size
        k = pred["intrinsics"][0].float().cpu().numpy()
        mh, mw = pred["img_no_norm"].shape[1:3]
        sx, sy = w / mw, h / mh
        frames.append({"file": path.name, "width": w, "height": h,
                       "K": [k[0, 0] * sx, k[1, 1] * sy, k[0, 2] * sx, k[1, 2] * sy],
                       "world_from_camera": pred["camera_poses"][0].float().cpu().numpy().astype(np.float64)})
        pts = pred["pts3d"][0].float().cpu().numpy().reshape(-1, 3)
        valid = pred["mask"][0].cpu().numpy().reshape(-1).astype(bool)
        points.append(pts[valid][:: max(1, valid.sum() // 4000)])
        torch.cuda.empty_cache()
    return frames, np.concatenate(points) if points else np.zeros((0, 3))


def _poses(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    from PIL import Image

    manifest = _load_manifest(io_, params["refs"])
    names = [f["file"] for f in manifest["frames"]]
    room = manifest.get("mode") == "room"
    with tempfile.TemporaryDirectory() as tmp:
        tmpd = Path(tmp)
        paths = _fetch_frames(io_, manifest["framesUri"], names, tmpd / "images")
        sizes = {}
        for p in paths:
            with Image.open(p) as im:
                sizes[p.name] = im.size
        frames, points, source, frames_uri = None, np.zeros((0, 3)), "device", manifest["framesUri"]
        if params.get("use_poses"):
            frames = _device_cameras(manifest, sizes)
        metric = frames is not None
        if frames is None:
            got = _colmap(tmpd / "images", tmpd / "colmap")
            if got and len(got[0]) >= MIN_REGISTERED_SHARE * len(names):
                frames, points, undist = got
                source = "colmap_global"
                for p in sorted(undist.iterdir()):  # cameras.json K is for these undistorted frames
                    io_.upload(output_uri, f"frames/{p.name}", p.read_bytes(), "image/jpeg")
                frames_uri = _join(output_uri, "frames")
                metric = _align_to_device(frames, points, manifest)
            else:
                frames, points = _mapanything_cameras(paths)
                source = "mapanything_apache"
                metric = True  # MapAnything predicts metric scale
        sim = normalize_scene([f["world_from_camera"] for f in frames], metric=metric, room=room)
        for f in frames:
            f["world_from_camera"] = sim.camera(f["world_from_camera"])
        doc = cameras_json(frames, metric=metric, pose_source=source)
        doc["framesUri"] = frames_uri
        if len(points):
            buf = io.BytesIO()
            np.save(buf, sim.points(points).astype(np.float32))
            doc["points"] = io_.upload(output_uri, "points.npy", buf.getvalue(), "application/octet-stream")
        name = io_.upload(output_uri, "cameras.json", json.dumps(doc).encode(), "application/json")
    return {"cameras": name}, {"registered": len(frames), "coverage": round(len(frames) / max(1, len(names)), 3),
                               "pose_source": source, "metric": metric}


def _align_to_device(frames: list[dict], points: np.ndarray, manifest: dict) -> bool:
    """When some frames carry ARCore/ARKit poses, fit SfM → device (metric, gravity) in place."""
    device = {f["file"]: pose_from_device(f["pose"]) for f in manifest["frames"] if f.get("pose")}
    pairs = [(f["world_from_camera"][:3, 3], device[f["file"]][:3, 3]) for f in frames if f["file"] in device]
    if len(pairs) < 5:
        return False
    s, r, t = umeyama(np.array([p[0] for p in pairs]), np.array([p[1] for p in pairs]))
    sim = Similarity(s, r, t)
    for f in frames:
        f["world_from_camera"] = sim.camera(f["world_from_camera"])
    if len(points):
        points[:] = sim.points(points)
    return True


# ── scan_reconstruct: Gaussian splat (gsplat, Apache-2.0) ────────────────────


def _splat(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    import torch
    import torch.nn.functional as F  # noqa: N812
    from gsplat import DefaultStrategy, rasterization
    from PIL import Image

    refs = params["refs"]
    manifest = _load_manifest(io_, refs)
    cam_doc = json.loads(io_.download(refs["cameras"]))
    cams = load_cameras(cam_doc)
    iterations = int(params.get("iterations", 7000))
    with tempfile.TemporaryDirectory() as tmp:
        tmpd = Path(tmp)
        names = [c["file"] for c in cams]
        paths = _fetch_frames(io_, cam_doc.get("framesUri") or manifest["framesUri"], names, tmpd / "images")
        masks = _fetch_masks(io_, refs, names, tmpd / "masks") if manifest.get("mode") != "room" else {}
        dev = "cuda"
        images, alphas, viewmats, ks = [], [], [], []
        for c, p in zip(cams, paths, strict=True):
            img = torch.from_numpy(np.asarray(Image.open(p).convert("RGB"), dtype=np.float32) / 255.0)
            images.append(img)
            if c["file"] in masks:
                m = Image.open(masks[c["file"]]).convert("L").resize((img.shape[1], img.shape[0]))
                alphas.append(torch.from_numpy(np.asarray(m, dtype=np.float32) / 255.0))
            else:
                alphas.append(None)
            viewmats.append(torch.from_numpy(np.linalg.inv(c["world_from_camera"]).astype(np.float32)))
            fx, fy, cx, cy = c["K"]
            ks.append(torch.tensor([[fx, 0, cx], [0, fy, cy], [0, 0, 1]], dtype=torch.float32))

        init = _initial_points(io_, cam_doc, output_uri, refs)
        n = len(init)
        dist = torch.cdist(init[: min(n, 4096)], init[: min(n, 4096)]).topk(4, largest=False).values[:, 1:].mean(1)
        scale0 = torch.log(dist.clamp_min(1e-4).mean()).item()
        sh_degree = 3
        params_t = torch.nn.ParameterDict({
            "means": torch.nn.Parameter(init.to(dev)),
            "scales": torch.nn.Parameter(torch.full((n, 3), scale0, device=dev)),
            "quats": torch.nn.Parameter(F.normalize(torch.randn(n, 4, device=dev), dim=-1)),
            "opacities": torch.nn.Parameter(torch.logit(torch.full((n,), 0.1, device=dev))),
            "sh0": torch.nn.Parameter(torch.zeros(n, 1, 3, device=dev)),
            "shN": torch.nn.Parameter(torch.zeros(n, (sh_degree + 1) ** 2 - 1, 3, device=dev)),
        })
        lrs = {"means": 1.6e-4, "scales": 5e-3, "quats": 1e-3, "opacities": 5e-2, "sh0": 2.5e-3, "shN": 2.5e-3 / 20}
        optimizers = {k: torch.optim.Adam([params_t[k]], lr=lr, eps=1e-15) for k, lr in lrs.items()}
        strategy = DefaultStrategy(refine_stop_iter=int(iterations * 0.8), reset_every=3000)
        strategy.check_sanity(params_t, optimizers)
        state = strategy.initialize_state(scene_scale=1.0)
        object_mode = manifest.get("mode") != "room"
        rng = np.random.default_rng(0)
        for step in range(iterations):
            i = int(rng.integers(len(images)))
            gt = images[i].to(dev)
            h, w = gt.shape[:2]
            colors = torch.cat([params_t["sh0"], params_t["shN"]], 1)
            render, alpha, info = rasterization(
                params_t["means"], params_t["quats"], torch.exp(params_t["scales"]),
                torch.sigmoid(params_t["opacities"]), colors, viewmats[i][None].to(dev), ks[i][None].to(dev),
                w, h, sh_degree=min(step // 1000, sh_degree), packed=False,
                backgrounds=torch.zeros(1, 3, device=dev) if object_mode else None)
            strategy.step_pre_backward(params_t, optimizers, state, step, info)
            if alphas[i] is not None:  # object scans: only the item, on a black background
                m = alphas[i].to(dev)
                target = gt * m[..., None]
                loss = (render[0] - target).abs().mean() + 0.1 * F.binary_cross_entropy(
                    alpha[0, ..., 0].clamp(1e-5, 1 - 1e-5), m)
            else:
                loss = (render[0] - gt).abs().mean()
            loss.backward()
            for opt in optimizers.values():
                opt.step()
                opt.zero_grad(set_to_none=True)
            strategy.step_post_backward(params_t, optimizers, state, step, info, packed=False)

        ply = _gaussian_ply(params_t)
        spz_bytes = _to_spz(params_t, sh_degree)
        out_ply = io_.upload(output_uri, "scene.ply", ply, "application/octet-stream")
        out_spz = io_.upload(output_uri, "scene.spz", spz_bytes, "application/octet-stream")
    return {"splat": out_spz, "splat_ply": out_ply}, {"gaussians": int(params_t["means"].shape[0]),
                                                      "iterations": iterations}


def _initial_points(io_: Io, cam_doc: dict, output_uri: str, refs: dict):
    import torch

    if cam_doc.get("points"):
        base = refs["cameras"].rsplit("/", 1)[0]
        pts = np.load(io.BytesIO(io_.download(_join(base, cam_doc["points"]))))
        if len(pts) >= 1000:
            return torch.from_numpy(pts[: 200_000].astype(np.float32))
    # No sparse points: start from a ball around the item (object scans sit at the origin).
    rng = np.random.default_rng(0)
    pts = rng.normal(size=(50_000, 3)).astype(np.float32)
    pts *= (0.25 * rng.random((50_000, 1)) ** (1 / 3) / np.linalg.norm(pts, axis=1, keepdims=True)).astype(np.float32)
    return torch.from_numpy(pts)


PLY_PROPS = ["x", "y", "z", "nx", "ny", "nz", "f_dc_0", "f_dc_1", "f_dc_2"]


def _gaussian_ply(p) -> bytes:
    """Standard 3DGS PLY layout (f_dc, f_rest coefficient-major per channel, pre-activation
    opacity and log-scales, wxyz rotation) — what splat viewers and our scan_mesh expect."""
    means = p["means"].detach().cpu().numpy()
    n = len(means)
    sh0 = p["sh0"].detach().cpu().numpy().reshape(n, 3)
    shn = p["shN"].detach().cpu().numpy().transpose(0, 2, 1).reshape(n, -1)
    cols = [means, np.zeros((n, 3), np.float32), sh0, shn, p["opacities"].detach().cpu().numpy()[:, None],
            p["scales"].detach().cpu().numpy(), p["quats"].detach().cpu().numpy()]
    data = np.concatenate(cols, axis=1).astype("<f4")
    names = (PLY_PROPS + [f"f_rest_{i}" for i in range(shn.shape[1])] + ["opacity"]
             + [f"scale_{i}" for i in range(3)] + [f"rot_{i}" for i in range(4)])
    header = "ply\nformat binary_little_endian 1.0\n" + f"element vertex {n}\n" + "".join(
        f"property float {k}\n" for k in names) + "end_header\n"
    return header.encode() + data.tobytes()


def read_gaussian_ply(data: bytes) -> dict[str, np.ndarray]:
    end = data.index(b"end_header\n") + len(b"end_header\n")
    header = data[:end].decode()
    names = [ln.split()[-1] for ln in header.splitlines() if ln.startswith("property")]
    n = int(next(ln for ln in header.splitlines() if ln.startswith("element vertex")).split()[-1])
    arr = np.frombuffer(data[end:], dtype="<f4", count=n * len(names)).reshape(n, len(names))
    col = {k: arr[:, i] for i, k in enumerate(names)}
    rest = sorted((k for k in names if k.startswith("f_rest_")), key=lambda k: int(k.rsplit("_", 1)[1]))
    shn = np.stack([col[k] for k in rest], 1).reshape(n, 3, -1).transpose(0, 2, 1) if rest else np.zeros((n, 0, 3))
    return {"means": np.stack([col["x"], col["y"], col["z"]], 1),
            "sh0": np.stack([col[f"f_dc_{i}"] for i in range(3)], 1)[:, None, :], "shN": shn,
            "opacities": col["opacity"], "scales": np.stack([col[f"scale_{i}"] for i in range(3)], 1),
            "quats": np.stack([col[f"rot_{i}"] for i in range(4)], 1)}


def _to_spz(p, sh_degree: int) -> bytes:
    """nianticlabs/spz Python binding (MIT): fill a GaussianCloud, pack from RUB (= glTF axes:
    +X right, +Y up, +Z back), so viewers get the same frame as the GLB."""
    import spz

    cloud = spz.GaussianCloud()
    cloud.sh_degree = sh_degree
    cloud.antialiased = False
    cloud.positions = p["means"].detach().cpu().numpy().astype(np.float32).reshape(-1)
    cloud.scales = p["scales"].detach().cpu().numpy().astype(np.float32).reshape(-1)  # log-scale
    wxyz = p["quats"].detach().cpu().numpy().astype(np.float32)
    cloud.rotations = np.ascontiguousarray(wxyz[:, [1, 2, 3, 0]]).reshape(-1)  # spz: x, y, z, w
    cloud.alphas = p["opacities"].detach().cpu().numpy().astype(np.float32).reshape(-1)  # pre-sigmoid
    cloud.colors = p["sh0"].detach().cpu().numpy().astype(np.float32).reshape(-1)  # SH DC, as in PLY f_dc
    cloud.sh = np.ascontiguousarray(p["shN"].detach().cpu().numpy().astype(np.float32)).reshape(-1)
    opts = spz.PackOptions()
    opts.from_coord = spz.CoordinateSystem.RUB
    return spz.save_spz_to_buffer(cloud, opts)


def scan_reconstruct(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    if int(params.get("iterations", 0)) == 0:
        return _poses(io_, output_uri, params)
    return _splat(io_, output_uri, params)


# ── scan_mesh: TSDF geometry, projective texture, gap fill ───────────────────


def _render_depths(splat: dict[str, np.ndarray], cams: list[dict]) -> list[tuple[np.ndarray, np.ndarray]]:
    """Expected depth + alpha per camera from the trained splat (gsplat render_mode "RGB+ED")."""
    import torch
    from gsplat import rasterization

    dev = "cuda"
    t = {k: torch.from_numpy(np.ascontiguousarray(v)).float().to(dev) for k, v in splat.items()}
    colors = torch.cat([t["sh0"], t["shN"]], 1)
    degree = int(math.isqrt(colors.shape[1]) - 1)
    out = []
    for c in cams:
        fx, fy, cx, cy = c["K"]
        k = torch.tensor([[[fx, 0, cx], [0, fy, cy], [0, 0, 1]]], dtype=torch.float32, device=dev)
        view = torch.from_numpy(np.linalg.inv(c["world_from_camera"]).astype(np.float32))[None].to(dev)
        with torch.no_grad():
            render, alpha, _ = rasterization(t["means"], t["quats"], torch.exp(t["scales"]),
                                             torch.sigmoid(t["opacities"]), colors, view, k, c["width"],
                                             c["height"], sh_degree=degree, render_mode="RGB+ED", packed=False)
        out.append((render[0, ..., 3].cpu().numpy(), alpha[0, ..., 0].cpu().numpy()))
    return out


def _mesh_geometry(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    import open3d as o3d
    import trimesh
    from PIL import Image

    refs = params["refs"]
    manifest = _load_manifest(io_, refs)
    cam_doc = json.loads(io_.download(refs["cameras"]))
    cams = load_cameras(cam_doc)
    splat = read_gaussian_ply(io_.download(refs["splat_ply"]))
    centres = np.stack([c["world_from_camera"][:3, 3] for c in cams])
    extent = float(np.percentile(np.linalg.norm(splat["means"], axis=1), 98)) * 2  # item size (centred)
    voxel = float(params.get("voxel_size") or 0) or max(extent / 512, 0.0005)
    room = manifest.get("mode") == "room"
    with tempfile.TemporaryDirectory() as tmp:
        names = [c["file"] for c in cams]
        masks = _fetch_masks(io_, refs, names, Path(tmp) / "masks") if not room else {}
        volume = o3d.pipelines.integration.ScalableTSDFVolume(
            voxel_length=voxel, sdf_trunc=voxel * 4, color_type=o3d.pipelines.integration.TSDFVolumeColorType.RGB8)
        depth_trunc = float(np.max(np.linalg.norm(centres, axis=1))) * (3 if room else 1.6)
        for c, (depth, alpha) in zip(cams, _render_depths(splat, cams), strict=True):
            keep = alpha > 0.5
            if c["file"] in masks:
                m = np.asarray(Image.open(masks[c["file"]]).convert("L").resize((c["width"], c["height"]))) > 127
                keep &= m
            d = np.where(keep, depth, 0).astype(np.float32)
            color = np.zeros((c["height"], c["width"], 3), np.uint8)  # geometry only; texture comes next
            rgbd = o3d.geometry.RGBDImage.create_from_color_and_depth(
                o3d.geometry.Image(color), o3d.geometry.Image(np.ascontiguousarray(d)), depth_scale=1.0, depth_trunc=depth_trunc,
                convert_rgb_to_intensity=False)
            fx, fy, cx, cy = c["K"]
            intr = o3d.camera.PinholeCameraIntrinsic(c["width"], c["height"], fx, fy, cx, cy)
            # Open3D's tutorial passes inv(camera pose) → integrate takes camera_from_world.
            volume.integrate(rgbd, intr, np.linalg.inv(c["world_from_camera"]))
        mesh = volume.extract_triangle_mesh()
    if not room and len(mesh.triangles):  # keep the item, drop floaters
        labels, counts, _ = mesh.cluster_connected_triangles()
        labels = np.asarray(labels)
        mesh.remove_triangles_by_mask(labels != int(np.argmax(np.asarray(counts))))
        mesh.remove_unreferenced_vertices()
    target = int(params.get("max_triangles", 400_000))
    if len(mesh.triangles) > target:
        mesh = mesh.simplify_quadric_decimation(target_number_of_triangles=target)
    mesh.compute_vertex_normals()
    tm = trimesh.Trimesh(np.asarray(mesh.vertices), np.asarray(mesh.triangles),
                         vertex_normals=np.asarray(mesh.vertex_normals), process=False)
    glb = tm.export(file_type="glb")
    return {"glb": io_.upload(output_uri, "mesh.glb", glb, "model/gltf-binary")}, {
        "triangles": len(tm.faces), "voxel_size": voxel}


def _load_mesh(io_: Io, uri: str):
    import trimesh

    return trimesh.load(io.BytesIO(io_.download(uri)), file_type="glb", force="mesh", process=False)


def _face_views(mesh, cams: list[dict], max_views: int = 60) -> tuple[np.ndarray, np.ndarray]:
    """Best camera per face: visible (Open3D ray cast from the camera hits this face first),
    facing the camera, close. Returns (best camera index or −1, score)."""
    import open3d as o3d

    scene = o3d.t.geometry.RaycastingScene()
    scene.add_triangles(o3d.core.Tensor(mesh.vertices.astype(np.float32)), o3d.core.Tensor(mesh.faces.astype(np.uint32)))
    centroids, normals = mesh.triangles_center, mesh.face_normals
    best = np.full(len(centroids), -1)
    score = np.zeros(len(centroids))
    step = max(1, len(cams) // max_views)
    for ci in range(0, len(cams), step):
        c = cams[ci]
        origin = c["world_from_camera"][:3, 3]
        to_face = centroids - origin
        dist = np.linalg.norm(to_face, axis=1)
        dirs = to_face / dist[:, None]
        cos = -(dirs * normals).sum(1)
        cam_from_world = np.linalg.inv(c["world_from_camera"])
        pc = centroids @ cam_from_world[:3, :3].T + cam_from_world[:3, 3]
        fx, fy, cx, cy = c["K"]
        with np.errstate(divide="ignore", invalid="ignore"):
            u, v = fx * pc[:, 0] / pc[:, 2] + cx, fy * pc[:, 1] / pc[:, 2] + cy
        in_view = (pc[:, 2] > 0) & (u >= 0) & (u < c["width"]) & (v >= 0) & (v < c["height"]) & (cos > 0.1)
        idx = np.nonzero(in_view)[0]
        if len(idx) == 0:
            continue
        rays = np.concatenate([np.broadcast_to(origin, (len(idx), 3)), dirs[idx]], 1).astype(np.float32)
        hit = scene.cast_rays(o3d.core.Tensor(rays))["primitive_ids"].numpy()
        visible = idx[hit == idx]
        s = cos[visible] / (1 + dist[visible])
        better = s > score[visible]
        best[visible[better]], score[visible[better]] = ci, s[better]
    return best, score


def _mesh_texture(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    """Projective texturing from the REAL frames: unwrap (xatlas), rasterize the UV atlas with
    oneova_raster's nvdiffrast-compatible API, colour each texel from its face's best frame."""
    import cv2
    import nvdiffrast.torch as dr
    import oneova_raster  # noqa: F401 — installs the `nvdiffrast.torch` shim (MIT, no NVIDIA code)
    import torch
    import trimesh
    import xatlas
    from PIL import Image

    refs = params["refs"]
    manifest = _load_manifest(io_, refs)
    cam_doc = json.loads(io_.download(refs["cameras"]))
    cams = load_cameras(cam_doc)
    mesh = _load_mesh(io_, refs["mesh"])
    size = int(params.get("texture_size", 4096))
    best, _ = _face_views(mesh, cams)
    ratio = not_filmed_ratio(mesh.area_faces, best >= 0)

    vmapping, faces, uvs = xatlas.parametrize(mesh.vertices, mesh.faces)
    verts = mesh.vertices[vmapping]
    face_cam = best  # xatlas keeps face order
    dev = "cuda" if torch.cuda.is_available() else "cpu"
    uv_clip = torch.from_numpy(np.concatenate([uvs * 2 - 1, np.zeros((len(uvs), 1)), np.ones((len(uvs), 1))], 1)
                               ).float()[None].to(dev)
    tri = torch.from_numpy(faces.astype(np.int32)).to(dev)
    rast, _ = dr.rasterize(dr.RasterizeCudaContext(device=dev), uv_clip, tri, resolution=[size, size])
    pos, _ = dr.interpolate(torch.from_numpy(verts).float()[None].to(dev), rast, tri)
    tri_id = (rast[0, ..., 3].long() - 1).cpu().numpy()
    pos = pos[0].cpu().numpy()
    texture = np.zeros((size, size, 3), np.uint8)
    filled = np.zeros((size, size), bool)
    with tempfile.TemporaryDirectory() as tmp:
        base = cam_doc.get("framesUri") or manifest["framesUri"]
        used = sorted({int(c) for c in np.unique(face_cam) if c >= 0})
        paths = dict(zip(used, _fetch_frames(io_, base, [cams[i]["file"] for i in used], Path(tmp)), strict=True))
        texel_face = np.where(tri_id >= 0, tri_id, 0)
        texel_cam = np.where(tri_id >= 0, face_cam[texel_face], -1)
        for ci, path in paths.items():
            sel = texel_cam == ci
            if not sel.any():
                continue
            c = cams[ci]
            img = cv2.cvtColor(cv2.imread(str(path)), cv2.COLOR_BGR2RGB)
            p = pos[sel]
            cam_from_world = np.linalg.inv(c["world_from_camera"])
            pc = p @ cam_from_world[:3, :3].T + cam_from_world[:3, 3]
            fx, fy, cx, cy = c["K"]
            u = (fx * pc[:, 0] / pc[:, 2] + cx).astype(np.float32)
            v = (fy * pc[:, 1] / pc[:, 2] + cy).astype(np.float32)
            texture[sel] = cv2.remap(img, u[:, None], v[:, None], cv2.INTER_LINEAR,
                                     borderMode=cv2.BORDER_REPLICATE)[:, 0]
            filled |= sel
    # Not-filmed texels and atlas gutters: inpaint so seams and unseen spots don't show black.
    texture = cv2.inpaint(texture, (~filled).astype(np.uint8) * 255, 3, cv2.INPAINT_TELEA)
    # oneova_raster row 0 = clip y −1 = v 0. trimesh uses OpenGL UVs (v = 0 at the image bottom) and
    # flips V itself when writing glTF, so store the atlas top-down: row 0 ↔ v = 1.
    texture = np.ascontiguousarray(texture[::-1])
    material = trimesh.visual.material.PBRMaterial(baseColorTexture=Image.fromarray(texture),
                                                   metallicFactor=0.0, roughnessFactor=0.7)
    out = trimesh.Trimesh(verts, faces, visual=trimesh.visual.TextureVisuals(uv=uvs, material=material),
                          process=False)
    glb = out.export(file_type="glb")
    return ({"glb": io_.upload(output_uri, "textured.glb", glb, "model/gltf-binary")},
            {"not_filmed_ratio": round(ratio, 4), "texture_size": size})


def _mesh_fill(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    """Close holes the camera never saw. Geometric fill always; generative fill with TRELLIS.2
    (through oneova_raster) only when OVA3D_TRELLIS_ENABLED=1 and the image was built with it."""
    import trimesh

    refs = params["refs"]
    mesh = _load_mesh(io_, refs["mesh"])
    cams = load_cameras(json.loads(io_.download(refs["cameras"])))
    before, _ = _face_views(mesh, cams)
    ratio = not_filmed_ratio(mesh.area_faces, before >= 0)
    generative = False
    if os.environ.get("OVA3D_TRELLIS_ENABLED") == "1" and ratio >= float(params.get("threshold", 0.05)):
        from .fill import generative_fill  # TRELLIS.2, MIT; nvdiffrast replaced by oneova_raster

        mesh, generative = generative_fill(io_, mesh, cams, params)
    trimesh.repair.fill_holes(mesh)
    trimesh.repair.fix_normals(mesh)
    glb = mesh.export(file_type="glb")
    # Filled surface still counts as "not filmed": buyers see the same badge.
    return ({"glb": io_.upload(output_uri, "filled.glb", glb, "model/gltf-binary")},
            {"not_filmed_ratio": round(ratio, 4), "generative_fill": generative})


def scan_mesh(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    step = params.get("step", "geometry")
    if step == "geometry":
        return _mesh_geometry(io_, output_uri, params)
    if step == "texture":
        return _mesh_texture(io_, output_uri, params)
    if step == "fill":
        return _mesh_fill(io_, output_uri, params)
    raise ValueError(f"unknown scan_mesh step {step}")


# ── project_points: defect box centres → surface hits ───────────────────────


def project_points(io_: Io, output_uri: str, params: dict[str, Any]) -> tuple[dict, dict]:
    import open3d as o3d

    refs = params["refs"]
    cams = {c["file"]: c for c in load_cameras(json.loads(io_.download(refs["cameras"])))}
    mesh = _load_mesh(io_, refs["mesh"])
    scene = o3d.t.geometry.RaycastingScene()
    scene.add_triangles(o3d.core.Tensor(mesh.vertices.astype(np.float32)), o3d.core.Tensor(mesh.faces.astype(np.uint32)))
    hits: list[dict | None] = []
    for pt in params.get("points", [])[:64]:
        c = cams.get(pt.get("frame"))
        if c is None:
            hits.append(None)
            continue
        o, d = pixel_rays(c["K"], c["world_from_camera"], np.array([[float(pt["x"]), float(pt["y"])]]),
                          c["width"], c["height"])
        ans = scene.cast_rays(o3d.core.Tensor(np.concatenate([o, d], 1).astype(np.float32)))
        t = float(ans["t_hit"].numpy()[0])
        if not math.isfinite(t):
            hits.append(None)
            continue
        n = ans["primitive_normals"].numpy()[0].astype(np.float64)
        if n @ d[0] > 0:
            n = -n
        hits.append({"position": (o[0] + d[0] * t).round(5).tolist(), "normal": (n / np.linalg.norm(n)).round(4).tolist()})
    return {}, {"hits": hits}


TASKS = {"scan_masks": scan_masks, "scan_reconstruct": scan_reconstruct, "scan_mesh": scan_mesh,
         "project_points": project_points}

__all__ = ["TASKS", "Io", "read_gaussian_ply"]
