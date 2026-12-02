# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Oneova
"""Pure-PyTorch triangle rasterizer and attribute interpolation.

Written from the public documentation of the nvdiffrast API (tensor shapes and
conventions), not from nvdiffrast source code.

Conventions (same as nvdiffrast):
  * ``pos`` is clip space ``(x, y, z, w)``. Pixel ``(row i, column j)`` has its centre at
    clip ``x = (2j + 1) / W - 1`` and ``y = (2i + 1) / H - 1``, so row 0 is ``y = -1``.
  * Output ``rast[..., :]`` = ``(u, v, z/w, triangle_id + 1)``; all zeros where empty.
    ``u, v`` are perspective-correct barycentrics with ``p = u*v0 + v*v1 + (1-u-v)*v2``.
  * ``rast_db`` = ``(du/dX, du/dY, dv/dX, dv/dY)`` in pixel units.
  * Closest ``z/w`` wins; pixels whose ``z/w`` is outside ``[-1, 1]`` are clipped.

Work is done in chunks bounded by the number of candidate pixels (pixels inside each
triangle's screen bounding box), so memory stays flat for any mesh size.
"""

from __future__ import annotations

import os
from collections.abc import Iterator, Sequence

import torch
from torch import Tensor

_ID_BITS = 31
_ID_MASK = (1 << _ID_BITS) - 1
_EMPTY_KEY = torch.iinfo(torch.int64).max

_chunk_pixels = int(os.environ.get("ONEOVA_RASTER_CHUNK_PIXELS", str(1 << 23)))


def set_chunk_pixels(n: int) -> None:
    """Set the max number of candidate pixels processed per pass (memory knob).

    About 150 bytes of temporary memory per candidate pixel; the default 8M is ~1.2 GB.
    """
    global _chunk_pixels
    if n < 1:
        raise ValueError("chunk size must be >= 1")
    _chunk_pixels = int(n)


def get_chunk_pixels() -> int:
    return _chunk_pixels


# --------------------------------------------------------------------------- helpers


def _resolution(resolution: Sequence[int]) -> tuple[int, int]:
    if len(resolution) != 2:
        raise ValueError("resolution must be [height, width]")
    h, w = int(resolution[0]), int(resolution[1])
    if h <= 0 or w <= 0:
        raise ValueError("resolution must be positive")
    return h, w


def _pixel_centres(pix: Tensor, h: int, w: int) -> tuple[Tensor, Tensor]:
    """Clip-space x, y of flat pixel indices. Must stay identical across passes."""
    col = pix % w
    row = pix // w
    x = (2 * col + 1).to(torch.float32) / w - 1.0
    y = (2 * row + 1).to(torch.float32) / h - 1.0
    return x, y


def _edge_coeffs(v: Tensor) -> Tensor:
    """Screen-space slopes of the homogeneous edge functions. v: (N,3,4) -> (N,3,2).

    ``e_i(p)`` is linear in the pixel centre; these are its d/dx and d/dy.
    """
    xyw = v[..., (0, 1, 3)]
    a = xyw[:, (1, 2, 0)]
    b = xyw[:, (2, 0, 1)]
    return torch.linalg.cross(a, b, dim=-1)[..., :2]


def _eval_edges(v: Tensor, x: Tensor, y: Tensor) -> Tensor:
    """Homogeneous 2D edge functions at pixel centres. v: (N,3,4), x/y: (N,) -> (N,3).

    ``e_i = det[v_j, v_k, (x, y, 1)]`` over (x, y, w) with (i, j, k) cyclic, evaluated
    after shifting the pixel to the origin (``x' = x_v - x * w_v``) for precision.
    Two triangles sharing an edge compute exactly negated values for it (same products,
    swapped subtraction), so a pixel centre is never missed by both (watertight).
    """
    xs = v[..., 0] - x[:, None] * v[..., 3]
    ys = v[..., 1] - y[:, None] * v[..., 3]
    j = (1, 2, 0)
    k = (2, 0, 1)
    return xs[:, j] * ys[:, k] - xs[:, k] * ys[:, j]


def _sortable_key(z: Tensor) -> Tensor:
    """Map float32 to int64 in [0, 2^32) preserving order."""
    bits = z.contiguous().view(torch.int32).to(torch.int64) & 0xFFFFFFFF
    neg = bits >= 0x80000000
    return torch.where(neg, (~bits) & 0xFFFFFFFF, bits | 0x80000000)


def _chunks_by_count(counts: Tensor, budget: int) -> Iterator[tuple[int, int]]:
    """Split a 1D tensor of per-item counts into [start, end) ranges with sum <= budget
    (an item larger than the budget gets a range of its own)."""
    n = int(counts.numel())
    if n == 0:
        return
    cs = torch.cumsum(counts, 0)
    start = 0
    while start < n:
        base = int(cs[start - 1]) if start > 0 else 0
        end = int(torch.searchsorted(cs, torch.tensor(base + budget, device=cs.device), right=True))
        end = max(end, start + 1)
        yield start, end
        start = end


def _flat_chunks(n: int, budget: int) -> Iterator[slice]:
    for s in range(0, n, budget):
        yield slice(s, min(s + budget, n))


# ------------------------------------------------------------------------- rasterize


def _cover(v: Tensor, h: int, w: int, keybuf: Tensor, budget: int) -> None:
    """Depth-test all triangles of one image into keybuf (H*W,) int64 (in place)."""
    f = v.shape[0]
    if f == 0:
        return
    dev = v.device
    xyw = v[..., (0, 1, 3)]
    det = torch.linalg.det(xyw.double())  # sign must be robust for tiny triangles
    wc = v[..., 3]
    finite = torch.isfinite(v).all(-1).all(-1) & torch.isfinite(det)
    all_front = (wc > 0).all(-1)
    any_front = (wc > 0).any(-1)
    keep = finite & (det != 0) & any_front

    # Screen bounding box in pixel indices. Triangles crossing w = 0 get the full screen.
    safe_w = torch.where(wc > 0, wc, torch.ones_like(wc))
    ndc = torch.nan_to_num(v[..., :2] / safe_w[..., None], nan=0.0, posinf=1e30, neginf=-1e30)
    lo = ndc.amin(1)
    hi = ndc.amax(1)
    jmin = torch.ceil(((lo[:, 0] + 1) * w - 1) / 2)
    jmax = torch.floor(((hi[:, 0] + 1) * w - 1) / 2)
    imin = torch.ceil(((lo[:, 1] + 1) * h - 1) / 2)
    imax = torch.floor(((hi[:, 1] + 1) * h - 1) / 2)
    full = ~all_front
    jmin = torch.where(full, torch.zeros_like(jmin), jmin).clamp(0, w)
    jmax = torch.where(full, torch.full_like(jmax, w - 1), jmax).clamp(-1, w - 1)
    imin = torch.where(full, torch.zeros_like(imin), imin).clamp(0, h)
    imax = torch.where(full, torch.full_like(imax, h - 1), imax).clamp(-1, h - 1)
    nx = (jmax - jmin + 1).clamp(min=0).to(torch.int64)
    ny = (imax - imin + 1).clamp(min=0).to(torch.int64)
    counts = nx * ny * keep.to(torch.int64)

    sel = torch.nonzero(counts > 0, as_tuple=True)[0]
    if sel.numel() == 0:
        return
    counts = counts[sel]
    sel_jmin = jmin[sel].to(torch.int64)
    sel_imin = imin[sel].to(torch.int64)
    sel_nx = nx[sel]
    sel_sign = torch.sign(det[sel])

    for s, e in _chunks_by_count(counts, budget):
        g_counts = counts[s:e]
        total = int(g_counts.sum())
        local = torch.repeat_interleave(torch.arange(e - s, device=dev), g_counts)
        starts = torch.cumsum(g_counts, 0) - g_counts
        offs = torch.arange(total, device=dev) - starts[local]
        gi = local + s
        gnx = sel_nx[gi]
        col = sel_jmin[gi] + offs % gnx
        row = sel_imin[gi] + offs // gnx
        del offs, local, starts, gnx
        pix = row * w + col
        x, y = _pixel_centres(pix, h, w)
        tri = sel[gi]
        vt = v[tri]
        ev = _eval_edges(vt, x, y)
        del x, y
        sgn = sel_sign[gi][:, None]
        ssum = ev.sum(-1)
        inside = ((ev * sgn) >= 0).all(-1) & ((ssum * sgn[:, 0]) > 0)
        lam = ev / ssum[:, None]
        zw = (lam * vt[..., 2]).sum(-1) / (lam * vt[..., 3]).sum(-1) + 0.0
        del vt, lam, ev
        inside &= (zw >= -1) & (zw <= 1)
        if not bool(inside.any()):
            continue
        key = (_sortable_key(zw[inside]) << _ID_BITS) | tri[inside]
        keybuf.scatter_reduce_(0, pix[inside], key, reduce="amin")


def _bary(v: Tensor, pix: Tensor, h: int, w: int, need_db: bool) -> tuple[Tensor, Tensor | None]:
    """(N,3,4) winning-triangle verts at flat pixels -> (N,3) [u, v, z/w], (N,4) db."""
    x, y = _pixel_centres(pix, h, w)
    ev = _eval_edges(v, x, y)
    s = ev.sum(-1, keepdim=True)
    lam = ev / s
    zw = (lam * v[..., 2]).sum(-1) / (lam * v[..., 3]).sum(-1)
    out = torch.stack([lam[:, 0], lam[:, 1], zw], -1)
    if not need_db:
        return out, None
    # d(lam_i)/dx = (c_i,x * s - e_i * sum_k c_k,x) / s^2 ; dx/dX = 2/W, dy/dY = 2/H.
    c = _edge_coeffs(v)
    sx = c[..., 0].sum(-1, keepdim=True)
    sy = c[..., 1].sum(-1, keepdim=True)
    dldx = (c[..., 0] * s - ev * sx) / (s * s) * (2.0 / w)
    dldy = (c[..., 1] * s - ev * sy) / (s * s) * (2.0 / h)
    db = torch.stack([dldx[:, 0], dldy[:, 0], dldx[:, 1], dldy[:, 1]], -1)
    return out, db


def rasterize(
    glctx: object,
    pos: Tensor,
    tri: Tensor,
    resolution: Sequence[int],
    ranges: Tensor | None = None,
    grad_db: bool = True,
) -> tuple[Tensor, Tensor]:
    """Drop-in for ``nvdiffrast.torch.rasterize`` (instance mode).

    pos: (B, V, 4) clip-space vertices (a (V, 4) tensor is treated as B = 1).
    tri: (F, 3) int triangle indices. resolution: [height, width].
    Returns (rast (B,H,W,4), rast_db (B,H,W,4) or (B,H,W,0) when grad_db is False).
    Differentiable w.r.t. ``pos`` through the barycentrics.
    """
    del glctx
    if ranges is not None:
        raise NotImplementedError("oneova_raster: range mode (ranges=...) is not implemented")
    if pos.dim() == 2:
        pos = pos.unsqueeze(0)
    if pos.dim() != 3 or pos.shape[-1] != 4:
        raise ValueError("pos must have shape (B, V, 4)")
    if tri.dim() != 2 or tri.shape[-1] != 3:
        raise ValueError("tri must have shape (F, 3)")
    if tri.shape[0] > _ID_MASK:
        raise ValueError("too many triangles")
    h, w = _resolution(resolution)
    dev = pos.device
    tri_l = tri.to(device=dev, dtype=torch.int64)
    posf = pos.to(torch.float32)
    bsz = posf.shape[0]
    budget = _chunk_pixels

    keybuf = torch.full((bsz, h * w), _EMPTY_KEY, dtype=torch.int64, device=dev)
    with torch.no_grad():
        for b in range(bsz):
            _cover(posf[b].detach()[tri_l], h, w, keybuf[b], budget)

    rast = torch.zeros((bsz, h * w, 4), dtype=torch.float32, device=dev)
    db = torch.zeros((bsz, h * w, 4 if grad_db else 0), dtype=torch.float32, device=dev)
    bidx, pidx = torch.nonzero(keybuf != _EMPTY_KEY, as_tuple=True)
    tid = keybuf[bidx, pidx] & _ID_MASK
    del keybuf
    for sl in _flat_chunks(int(bidx.numel()), budget):
        b_, p_, t_ = bidx[sl], pidx[sl], tid[sl]
        vt = posf[b_[:, None], tri_l[t_]]
        vals, dbv = _bary(vt, p_, h, w, grad_db)
        full_vals = torch.cat([vals, (t_ + 1).to(torch.float32)[:, None]], -1)
        rast.index_put_((b_, p_), full_vals)
        if dbv is not None:
            db.index_put_((b_, p_), dbv)
    return rast.view(bsz, h, w, 4), db.view(bsz, h, w, db.shape[-1])


# ----------------------------------------------------------------------- interpolate


def interpolate(
    attr: Tensor,
    rast: Tensor,
    tri: Tensor,
    rast_db: Tensor | None = None,
    diff_attrs: str | Sequence[int] | None = None,
) -> tuple[Tensor, Tensor]:
    """Drop-in for ``nvdiffrast.torch.interpolate``.

    attr: (V, C) or (B, V, C). Returns (out (B,H,W,C), out_da (B,H,W,2*K)) where out_da
    holds (dA/dX, dA/dY) per differentiated attribute, or has 0 channels if none.
    Differentiable w.r.t. ``attr``, ``rast`` and ``rast_db``.
    """
    if rast.dim() != 4 or rast.shape[-1] != 4:
        raise ValueError("rast must have shape (B, H, W, 4)")
    if attr.dim() == 2:
        attr = attr.unsqueeze(0)
    bsz, h, w, _ = rast.shape
    if attr.shape[0] not in (1, bsz):
        raise ValueError("attr batch must be 1 or match rast")
    nc = attr.shape[-1]
    dev = rast.device
    tri_l = tri.to(device=dev, dtype=torch.int64)

    if diff_attrs is None:
        da_idx: list[int] = []
    elif isinstance(diff_attrs, str):
        if diff_attrs != "all":
            raise ValueError("diff_attrs must be 'all' or a list of indices")
        da_idx = list(range(nc))
    else:
        da_idx = [int(i) for i in diff_attrs]
    if da_idx and rast_db is None:
        raise ValueError("diff_attrs requires rast_db")

    flat = rast.reshape(bsz, h * w, 4)
    tid = flat[..., 3].detach().to(torch.int64) - 1
    bidx, pidx = torch.nonzero(tid >= 0, as_tuple=True)
    out = torch.zeros((bsz, h * w, nc), dtype=attr.dtype, device=dev)
    out_da = torch.zeros((bsz, h * w, 2 * len(da_idx)), dtype=attr.dtype, device=dev)
    db_flat = rast_db.reshape(bsz, h * w, 4) if (da_idx and rast_db is not None) else None
    sel = torch.tensor(da_idx, dtype=torch.int64, device=dev)

    for sl in _flat_chunks(int(bidx.numel()), _chunk_pixels):
        b_, p_ = bidx[sl], pidx[sl]
        vids = tri_l[tid[b_, p_]]
        ab = b_ if attr.shape[0] == bsz else torch.zeros_like(b_)
        a = attr[ab[:, None], vids]  # (N, 3, C)
        uv = flat[b_, p_, :2]
        u = uv[:, 0:1]
        v = uv[:, 1:2]
        val = u * a[:, 0] + v * a[:, 1] + (1 - u - v) * a[:, 2]
        out.index_put_((b_, p_), val.to(out.dtype))
        if db_flat is not None:
            d = db_flat[b_, p_]  # (N,4): du/dX du/dY dv/dX dv/dY
            a0 = (a[:, 0] - a[:, 2])[:, sel]
            a1 = (a[:, 1] - a[:, 2])[:, sel]
            dx = a0 * d[:, 0:1] + a1 * d[:, 2:3]
            dy = a0 * d[:, 1:2] + a1 * d[:, 3:4]
            dval = torch.stack([dx, dy], -1).reshape(dx.shape[0], -1)
            out_da.index_put_((b_, p_), dval.to(out_da.dtype))
    return out.view(bsz, h, w, nc), out_da.view(bsz, h, w, out_da.shape[-1])
