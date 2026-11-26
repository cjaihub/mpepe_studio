"""Reader for COLMAP's text model (`colmap model_converter --output_type TXT`).

We read the documented text format instead of depending on pycolmap's Python API, so the
scan image only needs the `colmap` binary. Format: https://colmap.github.io/format.html
  cameras.txt  CAMERA_ID MODEL WIDTH HEIGHT PARAMS[]
  images.txt   IMAGE_ID QW QX QY QZ TX TY TZ CAMERA_ID NAME   (+ a 2D-points line per image)
  points3D.txt POINT3D_ID X Y Z R G B ERROR TRACK[]
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

import numpy as np

from .geometry import quat_wxyz_to_matrix, world_from_camera_colmap


@dataclass
class ColmapCamera:
    model: str
    width: int
    height: int
    params: list[float]

    def k(self) -> list[float]:
        """[fx, fy, cx, cy]. Undistorted models only (run image_undistorter first)."""
        p = self.params
        if self.model in ("SIMPLE_PINHOLE", "SIMPLE_RADIAL", "RADIAL"):
            return [p[0], p[0], p[1], p[2]]
        if self.model in ("PINHOLE", "OPENCV", "FULL_OPENCV"):
            return [p[0], p[1], p[2], p[3]]
        raise ValueError(f"unsupported camera model {self.model}")


def _lines(path: Path) -> list[str]:
    return [ln.strip() for ln in path.read_text().splitlines() if ln.strip() and not ln.startswith("#")]


def read_cameras(path: Path) -> dict[int, ColmapCamera]:
    out = {}
    for ln in _lines(path):
        parts = ln.split()
        out[int(parts[0])] = ColmapCamera(parts[1], int(parts[2]), int(parts[3]), [float(x) for x in parts[4:]])
    return out


def read_images(path: Path) -> dict[str, tuple[np.ndarray, int]]:
    """name → (world_from_camera 4×4, camera id). Every image has two lines; the second
    (2D points) may be empty, so read the raw lines rather than the filtered ones."""
    raw = [ln for ln in path.read_text().splitlines() if not ln.startswith("#")]
    out: dict[str, tuple[np.ndarray, int]] = {}
    i = 0
    while i < len(raw):
        ln = raw[i].strip()
        if not ln:
            i += 1
            continue
        parts = ln.split()
        q = np.array([float(x) for x in parts[1:5]])
        t = np.array([float(x) for x in parts[5:8]])
        out[" ".join(parts[9:])] = (world_from_camera_colmap(quat_wxyz_to_matrix(q), t), int(parts[8]))
        i += 2
    return out


def read_points(path: Path, max_points: int = 300_000) -> tuple[np.ndarray, np.ndarray]:
    xyz, rgb = [], []
    for ln in _lines(path)[:max_points]:
        p = ln.split()
        xyz.append([float(p[1]), float(p[2]), float(p[3])])
        rgb.append([int(p[4]), int(p[5]), int(p[6])])
    return np.asarray(xyz, dtype=np.float64).reshape(-1, 3), np.asarray(rgb, dtype=np.uint8).reshape(-1, 3)
