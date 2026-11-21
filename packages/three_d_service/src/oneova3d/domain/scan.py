"""Pure live-scan rules (no IO): part ids, scan.json validation, defect boxes, camera rays,
and the `products/{id}.scanParts` / `defects` mapping. Contract: docs/shops3d/live-scan/contract.md.

Camera file (`cameras.json`, written by the model server's `scan_reconstruct`):

    {"version": 1, "convention": "opencv", "axes": "gltf",
     "frames": [{"file": "f_0000.jpg", "width": 1920, "height": 1440,
                 "K": [fx, fy, cx, cy],                       # pixels
                 "world_from_camera": [16 floats, row-major]}]}

World = the model's glTF frame (metres, +Y up) so a hit point is directly a `<model-viewer>`
hotspot position. Camera axes are OpenCV (+X right, +Y down, +Z forward).
"""

from __future__ import annotations

import math
import re
import secrets
import struct
from dataclasses import dataclass, field
from typing import Any

from .errors import InvalidInput
from .glb import Glb
from .models import MAIN_PART, MAX_SCAN_PARTS, PartKind, ScanSession

# ── Part ids ─────────────────────────────────────────────────────────────────

_SLUG = re.compile(r"[^a-z0-9]+")


def part_id_for(kind: PartKind, label: str, existing: list[str]) -> str:
    """Stable, readable part id. Outside → "main" (re-scans replace it); inside → "interior";
    details → "detail_<label slug>" (numbered when the slug is taken or empty)."""
    if kind == PartKind.EXTERIOR:
        return MAIN_PART
    if kind == PartKind.INTERIOR:
        return "interior"
    slug = _SLUG.sub("_", label.lower()).strip("_")[:20].strip("_")
    base = f"detail_{slug}" if slug else "detail"
    if base not in existing and slug:
        return base
    n = 2 if slug else 1
    while f"{base}_{n}" in existing:
        n += 1
    return f"{base}_{n}"


def check_part_capacity(part_id: str, existing: list[str]) -> None:
    if part_id not in existing and len(existing) >= MAX_SCAN_PARTS:
        raise InvalidInput(f"A product can have up to {MAX_SCAN_PARTS} scanned parts. Re-scan one instead.")


# ── scan.json ────────────────────────────────────────────────────────────────

FRAME_NAME = re.compile(r"^f_\d{4}\.(jpg|jpeg|webp)$")
FRAME_TYPES = {"image/jpeg", "image/webp"}


@dataclass(frozen=True)
class ScanRules:
    min_frames: int = 60
    max_frames: int = 300
    min_sharp_frames: int = 45
    max_frame_bytes: int = 10 * 1024 * 1024
    min_duration_s: float = 5.0
    max_duration_s: float = 180.0
    relative_sharpness: float = 0.35  # frames below 35 % of the median sharpness are dropped
    min_coverage: float = 0.6  # share of azimuth bins filled before we warn


@dataclass
class FrameInfo:
    file: str
    key: str
    t: float
    sharpness: float | None
    intrinsics: list[float] | None
    pose: list[float] | None


@dataclass
class ManifestCheck:
    frames: list[FrameInfo]
    dropped: dict[str, int]
    has_poses: bool
    coverage: float | None
    duration_s: float
    mode: str
    device: dict[str, Any]
    tips: list[str] = field(default_factory=list)

    def summary(self) -> dict[str, Any]:
        return {"frames": len(self.frames), "dropped": self.dropped, "has_poses": self.has_poses,
                "coverage": self.coverage, "duration_s": self.duration_s, "mode": self.mode}


def _num(v: Any) -> float | None:
    return float(v) if isinstance(v, int | float) and not isinstance(v, bool) and math.isfinite(v) else None


def _pose(v: Any) -> list[float] | None:
    """16 finite floats, column-major world_from_camera with a rigid last row (0 0 0 1)."""
    if not isinstance(v, list) or len(v) != 16:
        return None
    vals = [_num(x) for x in v]
    if any(x is None for x in vals):
        return None
    if any(abs(vals[i]) > 1e-4 for i in (3, 7, 11)) or abs(vals[15] - 1) > 1e-4:
        return None
    return vals  # type: ignore[return-value]


def _intrinsics(v: Any) -> list[float] | None:
    if not isinstance(v, list) or len(v) != 4:
        return None
    vals = [_num(x) for x in v]
    return vals if all(x is not None and x > 0 for x in vals) else None  # type: ignore[return-value]


def validate_manifest(raw: Any, scan: ScanSession, blobs: dict[str, tuple[int, str]],
                      rules: ScanRules | None = None) -> ManifestCheck:
    """Check scan.json against the session and the uploaded files (`blobs`: file name → (size, type)).

    Raises InvalidInput with seller-friendly tips when the capture can't make a good model."""
    r = rules or ScanRules()
    if not isinstance(raw, dict) or raw.get("version") != 1:
        raise InvalidInput("Scan details are missing or from an unsupported app version")
    for k, want in (("scanId", scan.scan_id), ("productId", scan.product_id), ("partId", scan.part_id)):
        if raw.get(k) != want:
            raise InvalidInput("Scan details don't match this scan")
    mode = raw.get("mode", "object")
    if mode not in ("object", "room"):
        raise InvalidInput("Unknown scan mode")
    duration = _num(raw.get("durationS")) or 0.0
    if not r.min_duration_s <= duration <= r.max_duration_s:
        raise InvalidInput(f"Scans must last between {int(r.min_duration_s)} s and {int(r.max_duration_s)} s")
    frames_raw = raw.get("frames")
    if not isinstance(frames_raw, list) or not frames_raw:
        raise InvalidInput("The scan has no frames")
    if len(frames_raw) > r.max_frames:
        raise InvalidInput(f"Too many frames (max {r.max_frames})")

    dropped = {"missing": 0, "blurry": 0, "exposure": 0}
    seen: set[str] = set()
    candidates: list[tuple[FrameInfo, float | None]] = []
    for f in frames_raw:
        if not isinstance(f, dict):
            raise InvalidInput("Malformed frame entry")
        name = f.get("file")
        if not isinstance(name, str) or not FRAME_NAME.match(name) or name in seen:
            raise InvalidInput("Frame names must be unique, like f_0000.jpg")
        seen.add(name)
        blob = blobs.get(name)
        if blob is None:
            dropped["missing"] += 1
            continue
        size, ctype = blob
        if ctype not in FRAME_TYPES or size > r.max_frame_bytes or size == 0:
            raise InvalidInput(f"{name} must be a JPEG or WebP under {r.max_frame_bytes // 2**20} MB")
        exposure = _num(f.get("exposure"))
        if exposure is not None and not 0.05 <= exposure <= 0.95:
            dropped["exposure"] += 1
            continue
        info = FrameInfo(file=name, key=f"{scan.storage_prefix}{name}", t=_num(f.get("t")) or 0.0,
                         sharpness=_num(f.get("sharpness")), intrinsics=_intrinsics(f.get("intrinsics")),
                         pose=_pose(f.get("pose")))
        candidates.append((info, info.sharpness))

    if len(candidates) + dropped["exposure"] < r.min_frames:
        raise InvalidInput(f"Only {len(candidates)} frames arrived (need {r.min_frames}). "
                           "Keep the app open until the upload finishes.")
    sharp = sorted(s for _, s in candidates if s is not None)
    cutoff = sharp[len(sharp) // 2] * r.relative_sharpness if sharp else None
    frames: list[FrameInfo] = []
    for info, s in candidates:
        if cutoff is not None and s is not None and s < cutoff:
            dropped["blurry"] += 1
            continue
        frames.append(info)
    frames.sort(key=lambda fi: (fi.t, fi.file))

    tips: list[str] = []
    if len(frames) < r.min_sharp_frames:
        raise InvalidInput("Too many frames are blurry. Move the phone more slowly and scan again.",
                           details={"tips": ["Move slowly and keep the item in view",
                                             "Turn on more light"]})
    if dropped["blurry"] > len(frames) // 3:
        tips.append("Some frames were blurry. Moving a little slower gives sharper detail.")
    if dropped["exposure"]:
        tips.append("Some frames were too dark or too bright.")

    coverage = None
    cov = raw.get("coverage")
    if isinstance(cov, dict):
        bins, filled = _num(cov.get("azimuthBins")), _num(cov.get("filled"))
        if bins and filled is not None and bins > 0:
            coverage = max(0.0, min(1.0, filled / bins))
            if coverage < r.min_coverage:
                tips.append("Part of the item wasn't filmed. Walk all the way around it next time.")
    with_pose = sum(1 for fi in frames if fi.pose)
    device = raw.get("device") if isinstance(raw.get("device"), dict) else {}
    return ManifestCheck(frames=frames, dropped=dropped, has_poses=with_pose >= 0.8 * len(frames),
                         coverage=coverage, duration_s=duration, mode=mode,
                         device={k: str(v)[:80] for k, v in list(device.items())[:6]}, tips=tips)


def sample_evenly(items: list[Any], n: int) -> list[Any]:
    if n <= 0 or not items:
        return []
    if len(items) <= n:
        return list(items)
    step = len(items) / n
    return [items[int(i * step + step / 2)] for i in range(n)]


# ── Defect detection output ─────────────────────────────────────────────────

DEFECT_KINDS = {"scratch", "dent", "stain", "tear", "crack", "missing_part", "wear", "other"}
MAX_DEFECTS = 30


@dataclass(frozen=True)
class DefectBox:
    frame: int  # index into the frames sent to the model
    kind: str
    label: str
    box: tuple[float, float, float, float]  # x0, y0, x1, y1 in 0..1
    confidence: float

    @property
    def center(self) -> tuple[float, float]:
        x0, y0, x1, y1 = self.box
        return (x0 + x1) / 2, (y0 + y1) / 2


def _box(v: Any, gemini: bool) -> tuple[float, float, float, float] | None:
    if not isinstance(v, list) or len(v) != 4:
        return None
    nums = [_num(x) for x in v]
    if any(x is None for x in nums):
        return None
    if gemini:  # Gemini's native box_2d: [ymin, xmin, ymax, xmax] in 0..1000
        y0, x0, y1, x1 = (x / 1000 for x in nums)  # type: ignore[operator]
    else:
        x0, y0, x1, y1 = nums  # type: ignore[misc]
        if max(nums) > 1.0 + 1e-6:  # some models answer in 0..1000 even when asked for 0..1
            x0, y0, x1, y1 = (x / 1000 for x in nums)  # type: ignore[operator]
    x0, x1 = sorted((max(0.0, min(1.0, x0)), max(0.0, min(1.0, x1))))
    y0, y1 = sorted((max(0.0, min(1.0, y0)), max(0.0, min(1.0, y1))))
    if x1 - x0 < 0.005 or y1 - y0 < 0.005:
        return None
    return x0, y0, x1, y1


def parse_defect_boxes(answer: Any, frame_count: int, *, min_confidence: float = 0.5) -> list[DefectBox]:
    """Normalize the `defect_detection` answer. Accepted shapes:
    {"frames": [{"frame": i, "defects": [{kind, label, box, confidence}]}]} or a flat
    {"defects": [{frame, kind, label, box | box_2d, confidence}]} (also under "items")."""
    if not isinstance(answer, dict):
        return []
    flat: list[tuple[Any, dict]] = []
    for fr in answer.get("frames") or []:
        if isinstance(fr, dict):
            for d in fr.get("defects") or []:
                flat.append((fr.get("frame"), d))
    for d in answer.get("defects") or answer.get("items") or []:
        if isinstance(d, dict):
            flat.append((d.get("frame"), d))
    out: list[DefectBox] = []
    for frame, d in flat:
        if not isinstance(d, dict) or not isinstance(frame, int) or isinstance(frame, bool):
            continue
        if not 0 <= frame < frame_count:
            continue
        conf = _num(d.get("confidence"))
        conf = 0.6 if conf is None else conf
        if conf < min_confidence:
            continue
        box = _box(d.get("box"), False) if "box" in d else _box(d.get("box_2d"), True)
        if box is None:
            continue
        kind = str(d.get("kind") or "other").lower().replace(" ", "_")
        kind = kind if kind in DEFECT_KINDS else "other"
        label = str(d.get("label") or kind.replace("_", " ").capitalize()).strip()[:80]
        out.append(DefectBox(frame=frame, kind=kind, label=label, box=box, confidence=min(1.0, conf)))
    out.sort(key=lambda b: -b.confidence)
    # The same scratch is often seen from several frames: keep the most confident per (kind, label).
    unique: dict[tuple[str, str], DefectBox] = {}
    for b in out:
        unique.setdefault((b.kind, b.label.lower()), b)
    return list(unique.values())[:MAX_DEFECTS]


def crop_rect(box: tuple[float, float, float, float], width: int, height: int,
              pad: float = 0.35, min_px: int = 160) -> tuple[int, int, int, int]:
    """Pixel crop around a defect box with context padding, clamped to the frame."""
    x0, y0, x1, y1 = box
    bw, bh = (x1 - x0) * width, (y1 - y0) * height
    side_w, side_h = max(bw * (1 + 2 * pad), min_px), max(bh * (1 + 2 * pad), min_px)
    cx, cy = (x0 + x1) / 2 * width, (y0 + y1) / 2 * height
    left = int(max(0, min(width - side_w, cx - side_w / 2)))
    top = int(max(0, min(height - side_h, cy - side_h / 2)))
    return left, top, int(min(width, left + side_w)), int(min(height, top + side_h))


# ── Camera rays & mesh hits ─────────────────────────────────────────────────

Vec3 = tuple[float, float, float]


def _sub(a: Vec3, b: Vec3) -> Vec3:
    return a[0] - b[0], a[1] - b[1], a[2] - b[2]


def _dot(a: Vec3, b: Vec3) -> float:
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]


def _cross(a: Vec3, b: Vec3) -> Vec3:
    return a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]


def _norm(a: Vec3) -> Vec3:
    n = math.sqrt(_dot(a, a)) or 1.0
    return a[0] / n, a[1] / n, a[2] / n


def camera_ray(camera: dict[str, Any], x: float, y: float) -> tuple[Vec3, Vec3]:
    """Ray through the normalized image point (x, y) ∈ [0,1]² of a cameras.json frame.
    Returns (origin, unit direction) in world (glTF) coordinates."""
    fx, fy, cx, cy = (float(v) for v in camera["K"])
    w, h = float(camera["width"]), float(camera["height"])
    m = [float(v) for v in camera["world_from_camera"]]  # row-major 4×4
    u, v = x * w, y * h
    d_cam = ((u - cx) / fx, (v - cy) / fy, 1.0)
    d_world = (
        m[0] * d_cam[0] + m[1] * d_cam[1] + m[2] * d_cam[2],
        m[4] * d_cam[0] + m[5] * d_cam[1] + m[6] * d_cam[2],
        m[8] * d_cam[0] + m[9] * d_cam[1] + m[10] * d_cam[2],
    )
    return (m[3], m[7], m[11]), _norm(d_world)


def project_point(camera: dict[str, Any], p: Vec3) -> tuple[float, float] | None:
    """Inverse of camera_ray: world point → normalized image point (None when behind the camera)."""
    fx, fy, cx, cy = (float(v) for v in camera["K"])
    m = [float(v) for v in camera["world_from_camera"]]
    t = (m[3], m[7], m[11])
    d = _sub(p, t)
    # camera_from_world rotation = transpose of R
    xc = m[0] * d[0] + m[4] * d[1] + m[8] * d[2]
    yc = m[1] * d[0] + m[5] * d[1] + m[9] * d[2]
    zc = m[2] * d[0] + m[6] * d[1] + m[10] * d[2]
    if zc <= 1e-9:
        return None
    return (fx * xc / zc + cx) / float(camera["width"]), (fy * yc / zc + cy) / float(camera["height"])


def look_at_camera(eye: Vec3, target: Vec3, *, width: int = 1920, height: int = 1440,
                   fov_y_deg: float = 60.0, file: str = "") -> dict[str, Any]:
    """A cameras.json frame (OpenCV axes, world +Y up) looking from eye at target. Synthetic cameras
    for tests and the dev provider."""
    f = _norm(_sub(target, eye))
    x = _norm(_cross(f, (0.0, 1.0, 0.0)))
    y = _cross(f, x)
    focal = (height / 2) / math.tan(math.radians(fov_y_deg) / 2)
    m = [x[0], y[0], f[0], eye[0],
         x[1], y[1], f[1], eye[1],
         x[2], y[2], f[2], eye[2],
         0.0, 0.0, 0.0, 1.0]
    return {"file": file, "width": width, "height": height, "K": [focal, focal, width / 2, height / 2],
            "world_from_camera": m}


Triangle = tuple[Vec3, Vec3, Vec3]


def ray_triangle(origin: Vec3, direction: Vec3, tri: Triangle, eps: float = 1e-9) -> float | None:
    """Möller–Trumbore; returns distance t > 0 along the ray, or None."""
    a, b, c = tri
    e1, e2 = _sub(b, a), _sub(c, a)
    p = _cross(direction, e2)
    det = _dot(e1, p)
    if abs(det) < eps:
        return None
    inv = 1.0 / det
    s = _sub(origin, a)
    u = _dot(s, p) * inv
    if u < 0 or u > 1:
        return None
    q = _cross(s, e1)
    v = _dot(direction, q) * inv
    if v < 0 or u + v > 1:
        return None
    t = _dot(e2, q) * inv
    return t if t > eps else None


def cast_ray(origin: Vec3, direction: Vec3, triangles: list[Triangle]) -> tuple[Vec3, Vec3] | None:
    """Nearest hit → (position, normal facing the camera). Pure Python: for tests and small meshes;
    the GPU server uses Open3D's RaycastingScene with the same ray construction."""
    best: tuple[float, Triangle] | None = None
    for tri in triangles:
        t = ray_triangle(origin, direction, tri)
        if t is not None and (best is None or t < best[0]):
            best = (t, tri)
    if best is None:
        return None
    t, (a, b, c) = best
    n = _norm(_cross(_sub(b, a), _sub(c, a)))
    if _dot(n, direction) > 0:
        n = (-n[0], -n[1], -n[2])
    pos = (origin[0] + direction[0] * t, origin[1] + direction[1] * t, origin[2] + direction[2] * t)
    return pos, n


_COMPONENT = {5121: ("B", 1), 5123: ("H", 2), 5125: ("I", 4)}


def glb_triangles(glb: Glb, max_triangles: int = 200_000) -> list[Triangle]:
    """Triangles of every TRIANGLES primitive (node transforms ignored: scan meshes are baked)."""
    doc, data = glb.doc, bytes(glb.bin)
    accessors, views = doc.get("accessors", []), doc.get("bufferViews", [])

    def read(acc_idx: int, fmt: str, size: int, comps: int) -> list[tuple]:
        acc = accessors[acc_idx]
        view = views[acc["bufferView"]]
        base = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
        stride = view.get("byteStride") or size * comps
        return [struct.unpack_from("<" + fmt * comps, data, base + i * stride) for i in range(acc["count"])]

    tris: list[Triangle] = []
    for mesh in doc.get("meshes", []):
        for prim in mesh.get("primitives", []):
            if prim.get("mode", 4) != 4 or "POSITION" not in prim.get("attributes", {}):
                continue
            pos = read(prim["attributes"]["POSITION"], "f", 4, 3)
            if "indices" in prim:
                acc = accessors[prim["indices"]]
                fmt, size = _COMPONENT[acc["componentType"]]
                idx = [i[0] for i in read(prim["indices"], fmt, size, 1)]
            else:
                idx = list(range(len(pos)))
            for i in range(0, len(idx) - 2, 3):
                tris.append((pos[idx[i]], pos[idx[i + 1]], pos[idx[i + 2]]))
                if len(tris) >= max_triangles:
                    raise InvalidInput("Mesh too large for in-process ray casting")
    return tris


def vec3_str(v: Vec3, digits: int = 4) -> str:
    """model-viewer hotspot format: "x y z" in metres."""
    return " ".join(f"{round(c, digits) + 0.0:g}" for c in v)


# ── products/{id} fields written by finalize ────────────────────────────────


def defect_id() -> str:
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"
    return "d_" + "".join(secrets.choice(alphabet) for _ in range(12))


def ai_defect(box: DefectBox, *, part_id: str, photo_url: str, position: Vec3, normal: Vec3) -> dict[str, Any]:
    return {"id": defect_id(), "kind": box.kind, "label": box.label, "note": "", "photoUrl": photo_url,
            "partId": part_id, "position": vec3_str(position), "normal": vec3_str(normal),
            "source": "ai", "confirmed": False}


def merge_defects(existing: list[dict[str, Any]], new_ai: list[dict[str, Any]], part_id: str) -> list[dict[str, Any]]:
    """A re-scan replaces the part's unconfirmed AI finds. Seller defects and confirmed AI defects
    stay first; the total is capped at 30 (contract)."""
    keep = [d for d in existing if isinstance(d, dict) and not (
        d.get("source") == "ai" and not d.get("confirmed") and d.get("partId", MAIN_PART) == part_id)]
    return (keep + new_ai)[:MAX_DEFECTS]


def scan_part_entry(*, part_id: str, kind: str, label: str, glb_url: str, usdz_url: str | None,
                    splat_url: str | None, poster_url: str | None, not_filmed_ratio: float | None,
                    library_asset_id: str | None = None) -> dict[str, Any]:
    entry: dict[str, Any] = {"id": part_id, "kind": kind, "label": label or _default_label(kind),
                             "glbUrl": glb_url}
    for k, v in (("usdzUrl", usdz_url), ("splatUrl", splat_url), ("posterUrl", poster_url),
                 ("libraryAssetId", library_asset_id)):
        if v:
            entry[k] = v
    if not_filmed_ratio is not None:
        entry["notFilmedRatio"] = round(max(0.0, min(1.0, not_filmed_ratio)), 3)
    return entry


def _default_label(kind: str) -> str:
    return {"exterior": "Outside", "interior": "Inside"}.get(kind, "Detail")


def merge_scan_parts(existing: list[dict[str, Any]], entry: dict[str, Any]) -> list[dict[str, Any]]:
    """Replace the part in place (display order is kept), else append; "main" is always first."""
    parts = [p for p in existing if isinstance(p, dict) and p.get("id")]
    for i, p in enumerate(parts):
        if p["id"] == entry["id"]:
            parts[i] = entry
            break
    else:
        parts.append(entry)
    parts.sort(key=lambda p: 0 if p["id"] == MAIN_PART else 1)  # stable: others keep their order
    if len(parts) > MAX_SCAN_PARTS:
        raise InvalidInput(f"A product can have up to {MAX_SCAN_PARTS} scanned parts")
    return parts
