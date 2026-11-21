# SPDX-License-Identifier: MIT
"""CPU convention tests for oneova_raster (nvdiffrast-compatible semantics)."""

from __future__ import annotations

import sys

import oneova_raster
import pytest
import torch
from oneova_raster import interpolate, rasterize, texture

CTX = oneova_raster.dr.RasterizeCudaContext()


def clip(xy: list[list[float]], z: float = 0.0, w: float = 1.0) -> torch.Tensor:
    t = torch.tensor(xy, dtype=torch.float32)
    return torch.cat([t, torch.full_like(t[:, :1], z), torch.full_like(t[:, :1], w)], -1)


def centres(h: int, w: int) -> tuple[torch.Tensor, torch.Tensor]:
    x = (2 * torch.arange(w, dtype=torch.float64) + 1) / w - 1
    y = (2 * torch.arange(h, dtype=torch.float64) + 1) / h - 1
    yy, xx = torch.meshgrid(y, x, indexing="ij")
    return xx, yy


def ref_bary(v: torch.Tensor, h: int, w: int) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    """float64 reference for a w=1 triangle: (inside_strict, u, v) at pixel centres."""
    xx, yy = centres(h, w)
    v = v.double()
    (x0, y0), (x1, y1), (x2, y2) = v[0, :2], v[1, :2], v[2, :2]
    det = (x0 - x2) * (y1 - y2) - (x1 - x2) * (y0 - y2)
    u = ((xx - x2) * (y1 - y2) - (x1 - x2) * (yy - y2)) / det
    vv = ((x0 - x2) * (yy - y2) - (xx - x2) * (y0 - y2)) / det
    inside = (u > 1e-9) & (vv > 1e-9) & (1 - u - vv > 1e-9)
    return inside, u, vv


@pytest.fixture(autouse=True)
def _restore_chunk() -> None:
    old = oneova_raster.get_chunk_pixels()
    yield
    oneova_raster.set_chunk_pixels(old)


# ------------------------------------------------------------------ rasterize basics


def test_row0_is_clip_y_minus_one() -> None:
    # Triangle covering only the bottom half of clip space (y < 0) -> rows 0..H/2-1.
    pos = clip([[-1, -1], [1, -1], [-1, 0], [1, 0]])[None]
    tri = torch.tensor([[0, 1, 2], [1, 3, 2]], dtype=torch.int32)
    rast, _ = rasterize(CTX, pos, tri, [8, 8])
    cov = rast[0, ..., 3] > 0
    assert cov[:4].all() and not cov[4:].any()


def test_single_triangle_coverage_and_barycentrics() -> None:
    v = clip([[-0.9, -0.7], [0.8, -0.95], [0.1, 0.85]])
    h, w = 37, 53
    rast, db = rasterize(CTX, v[None], torch.tensor([[0, 1, 2]]), [h, w])
    inside, u, vv = ref_bary(v, h, w)
    got = rast[0, ..., 3] > 0
    assert torch.equal(got[inside], torch.ones_like(got[inside]))
    # Outside (allowing for exact-edge ties) nothing is covered.
    outside = (u < -1e-6) | (vv < -1e-6) | (1 - u - vv < -1e-6)
    assert not got[outside].any()
    torch.testing.assert_close(rast[0, ..., 0][got].double(), u[got], atol=1e-5, rtol=0)
    torch.testing.assert_close(rast[0, ..., 1][got].double(), vv[got], atol=1e-5, rtol=0)
    assert (rast[0, ..., 3][got] == 1).all()
    # p = u v0 + v v1 + (1-u-v) v2 reproduces the pixel centre.
    xx, yy = centres(h, w)
    uu, v_ = rast[0, ..., 0].double(), rast[0, ..., 1].double()
    vd = v.double()
    px = uu * vd[0, 0] + v_ * vd[1, 0] + (1 - uu - v_) * vd[2, 0]
    py = uu * vd[0, 1] + v_ * vd[1, 1] + (1 - uu - v_) * vd[2, 1]
    torch.testing.assert_close(px[got], xx[got], atol=1e-5, rtol=0)
    torch.testing.assert_close(py[got], yy[got], atol=1e-5, rtol=0)
    # Constant screen derivatives for an affine (w = 1) triangle.
    du_dx = (u[0, 1] - u[0, 0]).float()
    du_dy = (u[1, 0] - u[0, 0]).float()
    dv_dx = (vv[0, 1] - vv[0, 0]).float()
    dv_dy = (vv[1, 0] - vv[0, 0]).float()
    want = torch.stack([du_dx, du_dy, dv_dx, dv_dy])
    torch.testing.assert_close(db[0][got], want.expand(int(got.sum()), 4), atol=1e-5, rtol=0)


def test_empty_pixels_are_zero() -> None:
    v = clip([[-0.5, -0.5], [0.0, -0.5], [-0.5, 0.0]])
    rast, db = rasterize(CTX, v[None], torch.tensor([[0, 1, 2]]), [16, 16])
    empty = rast[0, ..., 3] == 0
    assert empty.any() and (~empty).any()
    assert (rast[0][empty] == 0).all()
    assert (db[0][empty] == 0).all()


def test_grad_db_false_returns_empty_db() -> None:
    v = clip([[-1, -1], [1, -1], [-1, 1]])
    _, db = rasterize(CTX, v[None], torch.tensor([[0, 1, 2]]), [4, 4], grad_db=False)
    assert db.shape == (1, 4, 4, 0)


def test_degenerate_and_behind_camera_triangles_are_skipped() -> None:
    pos = torch.cat([clip([[-1, -1], [1, 1], [0, 0]]), clip([[-1, -1], [1, -1], [-1, 1]], w=-1)])
    tri = torch.tensor([[0, 1, 2], [3, 4, 5]])
    rast, _ = rasterize(CTX, pos[None], tri, [8, 8])
    assert (rast == 0).all()


# ------------------------------------------------------------- watertight / depth


@pytest.mark.parametrize("seed", range(5))
def test_shared_edges_no_gaps_no_double_cover(seed: int) -> None:
    # Full-screen quad split into a fan of triangles around a random interior point,
    # plus a random diagonal: every pixel centre must be covered exactly once.
    g = torch.Generator().manual_seed(seed)
    c = (torch.rand(2, generator=g) * 1.6 - 0.8).tolist()
    corners = [[-1, -1], [1, -1], [1, 1], [-1, 1]]
    pos = clip(corners + [c])[None]
    tri = torch.tensor([[0, 1, 4], [1, 2, 4], [2, 3, 4], [3, 0, 4]])
    h, w = 61, 47
    rast, _ = rasterize(CTX, pos, tri, [h, w])
    assert (rast[0, ..., 3] > 0).all()
    # Each pixel's barycentrics must be valid for the triangle it was assigned.
    u, v = rast[0, ..., 0], rast[0, ..., 1]
    assert (u >= -1e-6).all() and (v >= -1e-6).all() and (1 - u - v >= -1e-6).all()


def test_random_grid_mesh_is_watertight() -> None:
    # Jittered n x n grid over [-1,1]^2 triangulated with random diagonals.
    g = torch.Generator().manual_seed(7)
    n = 12
    lin = torch.linspace(-1, 1, n + 1)
    yy, xx = torch.meshgrid(lin, lin, indexing="ij")
    jit = (torch.rand(n + 1, n + 1, 2, generator=g) - 0.5) * (1.6 / n)
    jit[0, :, 1] = jit[-1, :, 1] = 0
    jit[:, 0, 0] = jit[:, -1, 0] = 0
    xy = torch.stack([xx, yy], -1) + jit
    pos = torch.cat([xy.reshape(-1, 2), torch.zeros(xy.numel() // 2, 1), torch.ones(xy.numel() // 2, 1)], -1)
    faces = []
    for i in range(n):
        for j in range(n):
            a, b, c, d = (
                i * (n + 1) + j,
                i * (n + 1) + j + 1,
                (i + 1) * (n + 1) + j,
                (i + 1) * (n + 1) + j + 1,
            )
            if torch.rand(1, generator=g) < 0.5:
                faces += [[a, b, d], [a, d, c]]
            else:
                faces += [[a, b, c], [b, d, c]]
    rast, _ = rasterize(CTX, pos[None], torch.tensor(faces), [257, 199])
    assert (rast[0, ..., 3] > 0).all()


def test_nearest_depth_wins_and_out_of_range_depth_is_clipped() -> None:
    near = clip([[-1, -1], [1, -1], [-1, 1]], z=-0.2)
    far = clip([[-1, -1], [1, -1], [-1, 1]], z=0.5)
    pos = torch.cat([far, near])[None]
    tri = torch.tensor([[0, 1, 2], [3, 4, 5]])
    rast, _ = rasterize(CTX, pos, tri, [8, 8])
    m = rast[0, ..., 3] > 0
    assert (rast[0, ..., 3][m] == 2).all()
    torch.testing.assert_close(rast[0, ..., 2][m], torch.full_like(rast[0, ..., 2][m], -0.2))
    clipped = clip([[-1, -1], [1, -1], [-1, 1]], z=1.5)
    rast2, _ = rasterize(CTX, clipped[None], torch.tensor([[0, 1, 2]]), [8, 8])
    assert (rast2 == 0).all()


def test_equal_depth_tie_goes_to_lowest_triangle_id() -> None:
    t = clip([[-1, -1], [1, -1], [-1, 1]])
    pos = torch.cat([t, t])[None]
    rast, _ = rasterize(CTX, pos, torch.tensor([[0, 1, 2], [3, 4, 5]]), [8, 8])
    m = rast[0, ..., 3] > 0
    assert (rast[0, ..., 3][m] == 1).all()


def test_perspective_correct_barycentrics() -> None:
    # Vertices with different w: interpolating clip (x, y, w) with (u, v) and dividing
    # must land exactly on the pixel centre.
    v = torch.tensor([[-1.6, -1.2, 0.3, 2.0], [0.9, -0.8, 0.1, 1.0], [-0.2, 2.4, 0.5, 3.0]])
    h, w = 33, 29
    rast, _ = rasterize(CTX, v[None], torch.tensor([[0, 1, 2]]), [h, w])
    m = rast[0, ..., 3] > 0
    assert m.sum() > 50
    out, _ = interpolate(v[None], rast, torch.tensor([[0, 1, 2]]))
    xx, yy = centres(h, w)
    o = out[0].double()
    torch.testing.assert_close(o[..., 0][m] / o[..., 3][m], xx[m], atol=1e-5, rtol=0)
    torch.testing.assert_close(o[..., 1][m] / o[..., 3][m], yy[m], atol=1e-5, rtol=0)
    torch.testing.assert_close(rast[0, ..., 2][m].double(), (o[..., 2] / o[..., 3])[m], atol=1e-5, rtol=0)


def test_triangle_crossing_w_zero() -> None:
    # One vertex behind the camera: still rasterized where the interpolated w > 0.
    v = torch.tensor([[-0.5, -0.5, 0.0, 1.0], [0.5, -0.5, 0.0, 1.0], [0.0, 0.5, 0.0, -0.5]])
    rast, _ = rasterize(CTX, v[None], torch.tensor([[0, 1, 2]]), [32, 32])
    m = rast[0, ..., 3] > 0
    assert m.any()
    out, _ = interpolate(v[None], rast, torch.tensor([[0, 1, 2]]))
    assert (out[0, ..., 3][m] > 0).all()


# ------------------------------------------------------------------------ chunking


def random_mesh(seed: int, nf: int) -> tuple[torch.Tensor, torch.Tensor]:
    g = torch.Generator().manual_seed(seed)
    centre = torch.rand(nf, 1, 2, generator=g) * 2 - 1
    xy = centre + (torch.rand(nf, 3, 2, generator=g) - 0.5) * 0.4
    z = torch.rand(nf, 3, 1, generator=g) * 1.8 - 0.9
    pos = torch.cat([xy, z, torch.ones(nf, 3, 1)], -1).reshape(-1, 4)
    return pos, torch.arange(nf * 3).reshape(nf, 3)


def test_chunking_gives_identical_results() -> None:
    pos, tri = random_mesh(3, 300)
    ref, ref_db = rasterize(CTX, pos[None], tri, [64, 80])
    for n in (1, 7, 997, 10**5):
        oneova_raster.set_chunk_pixels(n)
        got, got_db = rasterize(CTX, pos[None], tri, [64, 80])
        assert torch.equal(got, ref) and torch.equal(got_db, ref_db)
        a, ad = interpolate(pos[None], got, tri, got_db, diff_attrs="all")
        oneova_raster.set_chunk_pixels(1 << 23)
        b, bd = interpolate(pos[None], ref, tri, ref_db, diff_attrs="all")
        assert torch.equal(a, b) and torch.equal(ad, bd)


def test_batch_matches_single() -> None:
    p1, tri = random_mesh(1, 50)
    p2, _ = random_mesh(2, 50)
    both, _ = rasterize(CTX, torch.stack([p1, p2]), tri, [32, 32])
    one, _ = rasterize(CTX, p1[None], tri, [32, 32])
    two, _ = rasterize(CTX, p2[None], tri, [32, 32])
    assert torch.equal(both[0], one[0]) and torch.equal(both[1], two[0])


# --------------------------------------------------------------------- interpolate


def test_interpolate_matches_manual() -> None:
    pos, tri = random_mesh(5, 40)
    attr = torch.randn(pos.shape[0], 5)
    rast, _ = rasterize(CTX, pos[None], tri, [40, 40])
    out, da = interpolate(attr, rast, tri)
    assert da.shape[-1] == 0
    for i in range(40):
        for j in range(40):
            t = int(rast[0, i, j, 3])
            if t == 0:
                assert (out[0, i, j] == 0).all()
                continue
            u, v = rast[0, i, j, 0], rast[0, i, j, 1]
            a0, a1, a2 = attr[tri[t - 1]]
            torch.testing.assert_close(out[0, i, j], u * a0 + v * a1 + (1 - u - v) * a2)


def test_interpolate_derivatives_match_finite_differences() -> None:
    v = torch.tensor([[-1.5, -1.2, 0.0, 1.0], [1.4, -1.6, 0.0, 1.5], [0.1, 1.9, 0.0, 2.5]])
    tri = torch.tensor([[0, 1, 2]])
    attr = torch.tensor([[0.0, 1.0], [1.0, 3.0], [0.5, -2.0]])
    rast, db = rasterize(CTX, v[None], tri, [64, 64])
    out, da = interpolate(attr, rast, tri, db, diff_attrs=[1])
    assert da.shape == (1, 64, 64, 2)
    m = rast[0, ..., 3] > 0
    inner = m[1:-1, 1:-1] & m[2:, 1:-1] & m[:-2, 1:-1] & m[1:-1, 2:] & m[1:-1, :-2]
    fx = (out[0, 1:-1, 2:, 1] - out[0, 1:-1, :-2, 1]) / 2
    fy = (out[0, 2:, 1:-1, 1] - out[0, :-2, 1:-1, 1]) / 2
    torch.testing.assert_close(da[0, 1:-1, 1:-1, 0][inner], fx[inner], atol=2e-3, rtol=2e-2)
    torch.testing.assert_close(da[0, 1:-1, 1:-1, 1][inner], fy[inner], atol=2e-3, rtol=2e-2)


def test_rasterize_and_interpolate_are_differentiable() -> None:
    pos = clip([[-0.8, -0.7], [0.9, -0.6], [0.0, 0.8]])[None].requires_grad_(True)
    attr = torch.tensor([[1.0], [2.0], [3.0]], requires_grad=True)
    rast, _ = rasterize(CTX, pos, torch.tensor([[0, 1, 2]]), [16, 16])
    out, _ = interpolate(attr, rast, torch.tensor([[0, 1, 2]]))
    out.sum().backward()
    assert pos.grad is not None and torch.isfinite(pos.grad).all() and pos.grad.abs().sum() > 0
    assert attr.grad is not None and attr.grad.sum() > 0


# ---------------------------------------------------------------- UV atlas (big)


def test_random_uv_atlas_coverage_ratio() -> None:
    # TRELLIS.2-style bake: uv*2-1, z=0, w=1. Random triangles in disjoint cells; pixel
    # coverage must match the analytic area ratio.
    g = torch.Generator().manual_seed(11)
    n = 64
    cells = torch.stack(torch.meshgrid(torch.arange(n), torch.arange(n), indexing="ij"), -1).reshape(-1, 2)
    local = torch.rand(cells.shape[0], 3, 2, generator=g) * 0.9 + 0.05
    uv = ((cells[:, None, :] + local) / n).reshape(-1, 2)
    faces = torch.arange(uv.shape[0]).reshape(-1, 3)
    e1 = local[:, 1] - local[:, 0]
    e2 = local[:, 2] - local[:, 0]
    area = 0.5 * (e1[:, 0] * e2[:, 1] - e1[:, 1] * e2[:, 0]).abs().sum() / (n * n)
    pos = torch.cat([uv * 2 - 1, torch.zeros_like(uv[:, :1]), torch.ones_like(uv[:, :1])], -1)
    oneova_raster.set_chunk_pixels(1 << 16)
    s = 1024
    rast, _ = rasterize(CTX, pos[None], faces, [s, s])
    ratio = float((rast[0, ..., 3] > 0).float().mean())
    assert abs(ratio - float(area)) < 0.01 * float(area) + 2e-3
    # Every covered texel maps back inside its own triangle.
    out, _ = interpolate(uv[None], rast, faces)
    m = rast[0, ..., 3] > 0
    tid = rast[0, ..., 3][m].long() - 1
    cell = (out[0][m] * n).floor().long()
    assert (cell[:, 0] * n + cell[:, 1] == tid).float().mean() > 0.999
    # Texel (row i, col j) maps to uv = ((j+.5)/S, (i+.5)/S).
    ii, jj = torch.nonzero(m, as_tuple=True)
    want = torch.stack([(jj + 0.5) / s, (ii + 0.5) / s], -1)
    torch.testing.assert_close(out[0][m], want, atol=1e-5, rtol=0)


def test_trellis2_chunked_loop_matches_single_call() -> None:
    # Mirrors o_voxel.postprocess.to_glb: rasterize face chunks and merge by mask.
    pos, faces = random_mesh(9, 500)
    pos[:, 2] = 0
    uv_rast = pos[None]
    s, step = 96, 128
    rast = torch.zeros((1, s, s, 4))
    for i in range(0, faces.shape[0], step):
        rc, _ = rasterize(CTX, uv_rast, faces[i : i + step], resolution=[s, s])
        mask = rc[..., 3:4] > 0
        rc[..., 3:4] += i
        rast = torch.where(mask, rc, rast)
    single, _ = rasterize(CTX, uv_rast, faces, [s, s])
    assert torch.equal(rast[..., 3] > 0, single[..., 3] > 0)
    p1, _ = interpolate(pos[None], rast, faces)
    p2, _ = interpolate(pos[None], single, faces)
    assert (p1 - p2).abs().max() < 0.5  # overlaps resolve differently; positions stay valid


# ------------------------------------------------------------------------ texture


def test_texture_linear_and_nearest() -> None:
    tex = torch.arange(4 * 6 * 2, dtype=torch.float32).reshape(1, 4, 6, 2)
    r, c = torch.meshgrid(torch.arange(4), torch.arange(6), indexing="ij")
    uv = torch.stack([(c + 0.5) / 6, (r + 0.5) / 4], -1)[None]
    torch.testing.assert_close(texture(tex, uv, filter_mode="linear"), tex)
    torch.testing.assert_close(texture(tex, uv, filter_mode="nearest"), tex)
    mid = torch.tensor([[[[2 / 6, 1 / 4]]]])  # between texels (0,1),(0,2),(1,1),(1,2)
    want = tex[0, 0:2, 1:3].mean((0, 1))
    torch.testing.assert_close(texture(tex, mid)[0, 0, 0], want)


def test_texture_boundary_modes() -> None:
    tex = torch.tensor([[[[1.0], [3.0]]]])  # 1 x 2
    uv = torch.tensor([[[[0.0, 0.5]]]])  # half-way between texel 0 and wrapped texel 1
    assert float(texture(tex, uv, boundary_mode="wrap")) == pytest.approx(2.0)
    assert float(texture(tex, uv, boundary_mode="clamp")) == pytest.approx(1.0)
    assert float(texture(tex, uv, boundary_mode="zero")) == pytest.approx(0.5)


def test_texture_mipmap_levels() -> None:
    tex = torch.rand(1, 8, 8, 3)
    mips = oneova_raster._texture.build_mips(tex)
    assert [m.shape[1] for m in mips] == [8, 4, 2, 1]
    torch.testing.assert_close(mips[-1][0, 0, 0], tex[0].mean((0, 1)))
    uv = torch.tensor([[[[3 / 16, 3 / 16]]]])  # level 0: exactly texel (1,1)
    one_texel = torch.tensor([[[[1 / 8, 0, 0, 1 / 8]]]])  # lod 0
    two_texel = one_texel * 2  # lod 1
    huge = one_texel * 64  # clamps to top level
    m1 = mips[1][0]  # level 1 (4x4): x = y = 0.25 -> weights 0.75 / 0.25
    lvl1 = 0.75 * (0.75 * m1[0, 0] + 0.25 * m1[0, 1]) + 0.25 * (0.75 * m1[1, 0] + 0.25 * m1[1, 1])
    torch.testing.assert_close(texture(tex, uv, two_texel)[0, 0, 0], lvl1)
    torch.testing.assert_close(texture(tex, uv, huge)[0, 0, 0], mips[-1][0, 0, 0])
    torch.testing.assert_close(texture(tex, uv, one_texel)[0, 0, 0], tex[0, 1, 1])
    # lod 0.5 blends level 0 and level 1 equally.
    half = one_texel * 2**0.5
    torch.testing.assert_close(texture(tex, uv, half)[0, 0, 0], 0.5 * (tex[0, 1, 1] + lvl1))
    near = texture(tex, uv, half * 1.1, filter_mode="linear-mipmap-nearest")[0, 0, 0]
    torch.testing.assert_close(near, lvl1)


def test_texture_gradient_reaches_texture() -> None:
    # TRELLIS v1 bake_texture(mode='opt') optimises the texture through dr.texture.
    tex = torch.zeros(1, 16, 16, 3, requires_grad=True)
    uv = torch.rand(1, 8, 8, 2)
    uv_da = torch.full((1, 8, 8, 4), 1 / 16)
    texture(tex, uv, uv_da).sum().backward()
    assert tex.grad is not None and tex.grad.sum() > 0


# ------------------------------------------------------------------------ install


def test_install_resolves_nvdiffrast_import() -> None:
    oneova_raster.uninstall()
    assert "nvdiffrast.torch" not in sys.modules
    oneova_raster.install()
    oneova_raster.install()  # idempotent
    import nvdiffrast.torch as dr  # noqa: PLC0415

    assert dr is oneova_raster.dr and oneova_raster.is_installed()
    from nvdiffrast.torch import RasterizeGLContext, interpolate, rasterize, texture  # noqa: F401, PLC0415

    with pytest.raises(NotImplementedError, match="antialias"):
        dr.antialias(None, None, None, None)
    with pytest.raises(NotImplementedError, match="DepthPeeler"):
        dr.DepthPeeler(None, None, None, None)
    with pytest.raises(AttributeError, match="does not exist"):
        dr.made_up_function  # noqa: B018
    oneova_raster.uninstall()
    assert not oneova_raster.is_installed()


def test_install_refuses_when_real_nvdiffrast_loaded() -> None:
    oneova_raster.uninstall()
    import types

    fake = types.ModuleType("nvdiffrast")
    sys.modules["nvdiffrast"] = fake
    try:
        with pytest.raises(RuntimeError, match="already imported"):
            oneova_raster.install()
    finally:
        del sys.modules["nvdiffrast"]


def test_utils3d_style_call() -> None:
    # utils3d.torch.rasterize_triangle_faces (TRELLIS v1): rasterize(grad_db=True) then
    # interpolate(uv, rast, faces, rast_db, diff_attrs='all') feeding dr.texture.
    pos, tri = random_mesh(4, 30)
    uvs = torch.rand(pos.shape[0], 2)
    rast, rast_db = rasterize(CTX, pos[None], tri, resolution=[24, 32], grad_db=True)
    uv_map, uv_dr = interpolate(uvs[None], rast, tri, rast_db, diff_attrs="all")
    assert uv_map.shape == (1, 24, 32, 2) and uv_dr.shape == (1, 24, 32, 4)
    tex = torch.rand(1, 64, 64, 3)
    assert texture(tex, uv_map, uv_dr).shape == (1, 24, 32, 3)
