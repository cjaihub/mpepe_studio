"""Camera and scene maths for the live-scan tasks (NumPy only, unit-tested on CPU).

Conventions (shared with packages/three_d_service/src/oneova3d/domain/scan.py):
  * cameras.json `world_from_camera` is a row-major 4×4 with OpenCV camera axes
    (+X right, +Y down, +Z forward), `K` = [fx, fy, cx, cy] in pixels of the stored frame.
  * World = glTF frame of the final model: metres when the phone gave metric poses, +Y up,
    origin at the item's centre.
  * ARCore/ARKit poses (scan.json `pose`) are column-major world_from_camera with OpenGL
    camera axes (+X right, +Y up, −Z forward).
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any

import numpy as np

OPENGL_TO_OPENCV = np.diag([1.0, -1.0, -1.0, 1.0])
TYPICAL_HANDHELD_DISTANCE_M = 0.6  # used to size non-metric reconstructions


def pose_from_device(pose16_colmajor: list[float]) -> np.ndarray:
    """ARCore/ARKit world_from_camera (column-major, OpenGL camera) → 4×4 OpenCV world_from_camera."""
    m = np.asarray(pose16_colmajor, dtype=np.float64).reshape(4, 4).T
    return m @ OPENGL_TO_OPENCV


def world_from_camera_colmap(r_cam_from_world: np.ndarray, t_cam_from_world: np.ndarray) -> np.ndarray:
    """COLMAP stores cam_from_world (x_cam = R x_world + t); invert it."""
    m = np.eye(4)
    m[:3, :3] = r_cam_from_world.T
    m[:3, 3] = -r_cam_from_world.T @ t_cam_from_world
    return m


def quat_wxyz_to_matrix(q: np.ndarray) -> np.ndarray:
    w, x, y, z = q / np.linalg.norm(q)
    return np.array([
        [1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
        [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
        [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)],
    ])


def umeyama(src: np.ndarray, dst: np.ndarray, with_scale: bool = True) -> tuple[float, np.ndarray, np.ndarray]:
    """Least-squares similarity with dst ≈ s·R·src + t (Umeyama 1991)."""
    mu_s, mu_d = src.mean(0), dst.mean(0)
    xs, xd = src - mu_s, dst - mu_d
    cov = xd.T @ xs / len(src)
    u, d, vt = np.linalg.svd(cov)
    sign = np.eye(3)
    if np.linalg.det(u) * np.linalg.det(vt) < 0:
        sign[2, 2] = -1
    r = u @ sign @ vt
    var_s = (xs ** 2).sum() / len(src)
    s = float(np.trace(np.diag(d) @ sign) / var_s) if with_scale and var_s > 0 else 1.0
    t = mu_d - s * r @ mu_s
    return s, r, t


def rotation_between(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """Smallest rotation taking unit vector a onto unit vector b."""
    a, b = a / np.linalg.norm(a), b / np.linalg.norm(b)
    v, c = np.cross(a, b), float(a @ b)
    if c < -1 + 1e-9:  # opposite: rotate π about any axis orthogonal to a
        axis = np.cross(a, [1.0, 0.0, 0.0])
        if np.linalg.norm(axis) < 1e-6:
            axis = np.cross(a, [0.0, 1.0, 0.0])
        axis /= np.linalg.norm(axis)
        return 2 * np.outer(axis, axis) - np.eye(3)
    vx = np.array([[0, -v[2], v[1]], [v[2], 0, -v[0]], [-v[1], v[0], 0]])
    return np.eye(3) + vx + vx @ vx / (1 + c)


def closest_point_to_rays(origins: np.ndarray, dirs: np.ndarray) -> np.ndarray:
    """Point minimising the squared distance to every ray (where the cameras were looking)."""
    dirs = dirs / np.linalg.norm(dirs, axis=1, keepdims=True)
    a = np.zeros((3, 3))
    b = np.zeros(3)
    for o, d in zip(origins, dirs, strict=True):
        p = np.eye(3) - np.outer(d, d)
        a += p
        b += p @ o
    return np.linalg.lstsq(a, b, rcond=None)[0]


@dataclass
class Similarity:
    s: float
    r: np.ndarray
    t: np.ndarray

    def points(self, p: np.ndarray) -> np.ndarray:
        return self.s * p @ self.r.T + self.t

    def camera(self, world_from_camera: np.ndarray) -> np.ndarray:
        out = np.eye(4)
        out[:3, :3] = self.r @ world_from_camera[:3, :3]
        out[:3, 3] = self.s * self.r @ world_from_camera[:3, 3] + self.t
        return out


def normalize_scene(world_from_cams: list[np.ndarray], *, metric: bool, room: bool = False) -> Similarity:
    """Gravity-up (+Y), centred on the item, metric scale when known.

    Up = mean of the cameras' up axes (people hold phones upright). Object scans centre on the
    point all optical axes pass closest to; room scans centre on the camera path. Non-metric
    reconstructions are scaled so the median camera distance is a typical hand-held 0.6 m."""
    cams = np.stack(world_from_cams)
    centres = cams[:, :3, 3]
    up = -cams[:, :3, 1].mean(0)  # OpenCV camera −Y is up in the image
    r = rotation_between(up, np.array([0.0, 1.0, 0.0]))
    target = centres.mean(0) if room else closest_point_to_rays(centres, cams[:, :3, 2])
    s = 1.0
    if not metric:
        dist = float(np.median(np.linalg.norm(centres - target, axis=1)))
        s = TYPICAL_HANDHELD_DISTANCE_M / dist if dist > 1e-9 else 1.0
    return Similarity(s=s, r=r, t=-s * r @ target)


def pixel_rays(k: list[float], world_from_camera: np.ndarray, xy_norm: np.ndarray, width: int,
               height: int) -> tuple[np.ndarray, np.ndarray]:
    """Rays (origins, unit directions) through normalized image points (N, 2) ∈ [0,1]²."""
    fx, fy, cx, cy = k
    u, v = xy_norm[:, 0] * width, xy_norm[:, 1] * height
    d_cam = np.stack([(u - cx) / fx, (v - cy) / fy, np.ones_like(u)], axis=1)
    d = d_cam @ world_from_camera[:3, :3].T
    d /= np.linalg.norm(d, axis=1, keepdims=True)
    o = np.broadcast_to(world_from_camera[:3, 3], d.shape).copy()
    return o, d


def project(k: list[float], world_from_camera: np.ndarray, pts: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """World points (N,3) → pixel coords (N,2) and camera depth z (N,)."""
    cam_from_world = np.linalg.inv(world_from_camera)
    pc = pts @ cam_from_world[:3, :3].T + cam_from_world[:3, 3]
    z = pc[:, 2]
    with np.errstate(divide="ignore", invalid="ignore"):
        uv = np.stack([k[0] * pc[:, 0] / z + k[2], k[1] * pc[:, 1] / z + k[3]], axis=1)
    return uv, z


def not_filmed_ratio(face_areas: np.ndarray, seen: np.ndarray) -> float:
    """Share of the surface (by area) that no kept frame saw."""
    total = float(face_areas.sum())
    return 0.0 if total <= 0 else float(face_areas[~seen].sum() / total)


def cameras_json(frames: list[dict[str, Any]], *, metric: bool, pose_source: str) -> dict[str, Any]:
    return {"version": 1, "convention": "opencv", "axes": "gltf", "metric": metric, "pose_source": pose_source,
            "frames": [{"file": f["file"], "width": int(f["width"]), "height": int(f["height"]),
                        "K": [float(x) for x in f["K"]],
                        "world_from_camera": [float(x) for x in np.asarray(f["world_from_camera"]).reshape(-1)]}
                       for f in frames]}


def load_cameras(doc: dict[str, Any]) -> list[dict[str, Any]]:
    return [{**f, "world_from_camera": np.asarray(f["world_from_camera"], dtype=np.float64).reshape(4, 4)}
            for f in doc["frames"]]
