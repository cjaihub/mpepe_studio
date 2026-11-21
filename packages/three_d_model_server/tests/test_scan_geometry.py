"""CPU tests for the scan maths (no GPU, no model weights): pip install numpy pytest."""

from __future__ import annotations

import math

import numpy as np
import pytest
from scan.colmap_text import read_cameras, read_images, read_points
from scan.geometry import (
    cameras_json,
    closest_point_to_rays,
    load_cameras,
    normalize_scene,
    not_filmed_ratio,
    pixel_rays,
    pose_from_device,
    project,
    quat_wxyz_to_matrix,
    rotation_between,
    umeyama,
)


def look_at(eye, target=(0, 0, 0)):
    """OpenCV world_from_camera looking from eye at target, world +Y up."""
    eye, target = np.asarray(eye, float), np.asarray(target, float)
    f = target - eye
    f /= np.linalg.norm(f)
    x = np.cross(f, [0, 1, 0])
    x /= np.linalg.norm(x)
    y = np.cross(f, x)
    m = np.eye(4)
    m[:3, :3] = np.stack([x, y, f], axis=1)
    m[:3, 3] = eye
    return m


K = [1000.0, 1000.0, 960.0, 720.0]


def test_device_pose_opengl_to_opencv():
    # ARCore camera at (0,0,1) looking down −Z (identity rotation, OpenGL axes), column-major
    pose = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 1, 1]
    m = pose_from_device(pose)
    assert m[:3, 3] == pytest.approx([0, 0, 1])
    assert m[:3, 2] == pytest.approx([0, 0, -1])  # OpenCV forward = −Z world
    assert m[:3, 1] == pytest.approx([0, -1, 0])  # OpenCV down = −Y world


def test_umeyama_recovers_similarity():
    rng = np.random.default_rng(1)
    src = rng.normal(size=(50, 3))
    r = quat_wxyz_to_matrix(np.array([0.9, 0.1, -0.3, 0.2]))
    dst = 2.5 * src @ r.T + np.array([1.0, -2.0, 0.5])
    s, r2, t = umeyama(src, dst)
    assert s == pytest.approx(2.5) and r2 == pytest.approx(r) and t == pytest.approx([1, -2, 0.5])


def test_rotation_between_and_opposite():
    a, b = np.array([0.2, 0.9, 0.1]), np.array([0.0, 1.0, 0.0])
    r = rotation_between(a, b)
    assert r @ (a / np.linalg.norm(a)) == pytest.approx(b)
    r2 = rotation_between(np.array([0, -1.0, 0]), b)
    assert r2 @ np.array([0, -1.0, 0]) == pytest.approx(b)


def test_closest_point_to_rays_finds_the_item():
    cams = [look_at((0.8 * math.sin(a), 0.2, 0.8 * math.cos(a)), (0.1, 0.0, -0.05)) for a in np.linspace(0, 6, 12)]
    p = closest_point_to_rays(np.stack([c[:3, 3] for c in cams]), np.stack([c[:3, 2] for c in cams]))
    assert p == pytest.approx([0.1, 0.0, -0.05], abs=1e-9)


def test_normalize_scene_gravity_centre_and_scale():
    # A reconstruction in an arbitrary frame: rotated, shifted and 3.7× too large.
    true = [look_at((0.6 * math.sin(a), 0.15, 0.6 * math.cos(a))) for a in np.linspace(0, 6, 16)]
    tilt = quat_wxyz_to_matrix(np.array([0.8, 0.4, 0.3, -0.2]))
    sfm = []
    for c in true:
        m = np.eye(4)
        m[:3, :3] = tilt @ c[:3, :3]
        m[:3, 3] = 3.7 * tilt @ c[:3, 3] + np.array([5.0, -1.0, 2.0])
        sfm.append(m)
    sim = normalize_scene(sfm, metric=False)
    fixed = [sim.camera(m) for m in sfm]
    centres = np.stack([m[:3, 3] for m in fixed])
    assert np.median(np.linalg.norm(centres, axis=1)) == pytest.approx(0.6 * math.hypot(1, 0.25), rel=0.1)
    assert -np.mean([m[:3, 1] for m in fixed], axis=0) @ [0, 1, 0] > 0.95  # cameras' up = +Y
    # projections are unchanged by the similarity (the same pixel sees the same surface point)
    p_world = sim.points(np.array([[5.0, -1.0, 2.0]]))  # the original item centre
    assert p_world[0] == pytest.approx([0, 0, 0], abs=1e-6)
    uv_a, _ = project(K, sfm[3], np.array([[5.0, -1.0, 2.0]]))
    uv_b, _ = project(K, fixed[3], p_world)
    assert uv_a[0] == pytest.approx(uv_b[0])


def test_metric_scene_keeps_scale():
    cams = [look_at((0.9 * math.sin(a), 0.3, 0.9 * math.cos(a))) for a in np.linspace(0, 6, 8)]
    assert normalize_scene(cams, metric=True).s == 1.0


def test_pixel_rays_hit_projected_points():
    cam = look_at((0.3, 0.4, 1.2), (0, 0, 0))
    pts = np.array([[0.0, 0.0, 0.0], [0.05, -0.02, 0.03]])
    uv, z = project(K, cam, pts)
    o, d = pixel_rays(K, cam, uv / [1920, 1440], 1920, 1440)
    back = o + d * np.linalg.norm(pts - o, axis=1, keepdims=True)
    assert back == pytest.approx(pts) and (z > 0).all()


def test_not_filmed_ratio():
    assert not_filmed_ratio(np.array([1.0, 2.0, 1.0]), np.array([True, False, True])) == 0.5
    assert not_filmed_ratio(np.array([]), np.array([], bool)) == 0.0


def test_cameras_json_round_trip():
    m = look_at((0, 0, 1))
    doc = cameras_json([{"file": "f_0000.jpg", "width": 1920, "height": 1440, "K": K, "world_from_camera": m}],
                       metric=True, pose_source="device")
    assert doc["convention"] == "opencv" and len(doc["frames"][0]["world_from_camera"]) == 16
    assert load_cameras(doc)[0]["world_from_camera"] == pytest.approx(m)


def test_colmap_text_reader(tmp_path):
    (tmp_path / "cameras.txt").write_text("# c\n1 PINHOLE 1920 1440 1500 1510 960 720\n2 SIMPLE_RADIAL 800 600 700 400 300 0.01\n")
    # identity rotation, t = (0, 0, 2): camera centre at (0, 0, -2)
    (tmp_path / "images.txt").write_text("# i\n1 1 0 0 0 0 0 2 1 f_0000.jpg\n\n2 1 0 0 0 1 0 0 2 f 1.jpg\n10 20 -1\n")
    (tmp_path / "points3D.txt").write_text("# p\n1 0.1 0.2 0.3 255 0 0 0.5 1 0\n")
    cams = read_cameras(tmp_path / "cameras.txt")
    assert cams[1].k() == [1500, 1510, 960, 720] and cams[2].k() == [700, 700, 400, 300]
    imgs = read_images(tmp_path / "images.txt")
    assert set(imgs) == {"f_0000.jpg", "f 1.jpg"}
    assert imgs["f_0000.jpg"][0][:3, 3] == pytest.approx([0, 0, -2]) and imgs["f 1.jpg"][1] == 2
    xyz, rgb = read_points(tmp_path / "points3D.txt")
    assert xyz.shape == (1, 3) and rgb.tolist() == [[255, 0, 0]]


class _T:  # stands in for a torch Parameter: .detach().cpu().numpy()
    def __init__(self, a):
        self.a = a

    def detach(self):
        return self

    def cpu(self):
        return self

    def numpy(self):
        return self.a


def test_gaussian_ply_round_trip():
    from scan.tasks import _gaussian_ply, read_gaussian_ply

    rng = np.random.default_rng(3)
    n = 5
    p = {"means": rng.normal(size=(n, 3)), "sh0": rng.normal(size=(n, 1, 3)), "shN": rng.normal(size=(n, 15, 3)),
         "opacities": rng.normal(size=n), "scales": rng.normal(size=(n, 3)), "quats": rng.normal(size=(n, 4))}
    data = _gaussian_ply({k: _T(v.astype(np.float32)) for k, v in p.items()})
    assert b"property float f_rest_44\n" in data and b"element vertex 5\n" in data
    back = read_gaussian_ply(data)
    for k, v in p.items():
        assert back[k] == pytest.approx(v.astype(np.float32), abs=1e-6), k
