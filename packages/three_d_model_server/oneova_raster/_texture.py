# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Oneova
"""Pure-PyTorch 2D texture sampling with mipmaps (``nvdiffrast.torch.texture`` subset).

Conventions (nvdiffrast's documented ones): ``tex`` is (B, H, W, C); ``uv`` in [0, 1]
with ``u`` along width and ``v`` along height, texel ``(row r, col c)`` centred at
``((c + 0.5) / W, (r + 0.5) / H)``; ``uv_da`` = (du/dX, du/dY, dv/dX, dv/dY).
Fully differentiable w.r.t. ``tex``, ``uv``, ``uv_da`` and ``mip_level_bias`` via autograd.
"""

from __future__ import annotations

import torch
import torch.nn.functional as F
from torch import Tensor

_FILTERS = ("nearest", "linear", "linear-mipmap-nearest", "linear-mipmap-linear")
_BOUNDARIES = ("wrap", "clamp", "zero")


def build_mips(tex: Tensor, max_mip_level: int | None = None) -> list[Tensor]:
    """Box-filtered mip chain of a (B, H, W, C) texture, halving down to 1x1."""
    levels = [tex]
    cur = tex.permute(0, 3, 1, 2)
    while (max_mip_level is None or len(levels) <= max_mip_level) and (
        cur.shape[-2] > 1 or cur.shape[-1] > 1
    ):
        nh, nw = max(1, cur.shape[-2] // 2), max(1, cur.shape[-1] // 2)
        if cur.shape[-2] == 2 * nh and cur.shape[-1] == 2 * nw:
            cur = F.avg_pool2d(cur, 2)
        else:
            cur = F.interpolate(cur, size=(nh, nw), mode="area")
        levels.append(cur.permute(0, 2, 3, 1))
    return levels


def _fix_index(i: Tensor, n: int, boundary: str) -> tuple[Tensor, Tensor | None]:
    if boundary == "wrap":
        return torch.remainder(i, n), None
    valid = (i >= 0) & (i < n) if boundary == "zero" else None
    return i.clamp(0, n - 1), valid


def _sample(tex: Tensor, b: Tensor, uv: Tensor, linear: bool, boundary: str) -> Tensor:
    """Sample one level. tex (Bt,H,W,C), b (N,) batch idx, uv (N,2) -> (N,C)."""
    _, h, w, _ = tex.shape
    bt = b if tex.shape[0] > 1 else torch.zeros_like(b)
    if not linear:
        x = torch.floor(uv[:, 0] * w).to(torch.int64)
        y = torch.floor(uv[:, 1] * h).to(torch.int64)
        x, vx = _fix_index(x, w, boundary)
        y, vy = _fix_index(y, h, boundary)
        out = tex[bt, y, x]
        if vx is not None and vy is not None:
            out = out * (vx & vy).to(out.dtype)[:, None]
        return out
    fx = uv[:, 0] * w - 0.5
    fy = uv[:, 1] * h - 0.5
    x0f = torch.floor(fx.detach())
    y0f = torch.floor(fy.detach())
    tx = (fx - x0f)[:, None]
    ty = (fy - y0f)[:, None]
    x0 = x0f.to(torch.int64)
    y0 = y0f.to(torch.int64)
    out = torch.zeros((uv.shape[0], tex.shape[-1]), dtype=tex.dtype, device=tex.device)
    for dy, wy in ((0, 1 - ty), (1, ty)):
        yi, vy = _fix_index(y0 + dy, h, boundary)
        for dx, wx in ((0, 1 - tx), (1, tx)):
            xi, vx = _fix_index(x0 + dx, w, boundary)
            tap = tex[bt, yi, xi] * (wx * wy)
            if vx is not None and vy is not None:
                tap = tap * (vx & vy).to(tap.dtype)[:, None]
            out = out + tap
    return out


def _lod(uv_da: Tensor, h: int, w: int) -> Tensor:
    """Isotropic LOD from the major axis of the pixel footprint in level-0 texels."""
    dudx = uv_da[..., 0] * w
    dudy = uv_da[..., 1] * w
    dvdx = uv_da[..., 2] * h
    dvdy = uv_da[..., 3] * h
    a = dudx * dudx + dvdx * dvdx
    c = dudy * dudy + dvdy * dvdy
    b = dudx * dudy + dvdx * dvdy
    disc = torch.sqrt(((a - c) ** 2 + 4 * b * b).clamp(min=1e-30))
    major = (0.5 * (a + c + disc)).clamp(min=1e-30)
    return 0.5 * torch.log2(major)


def texture(
    tex: Tensor,
    uv: Tensor,
    uv_da: Tensor | None = None,
    mip_level_bias: Tensor | None = None,
    mip: object | None = None,
    filter_mode: str = "auto",
    boundary_mode: str = "wrap",
    max_mip_level: int | None = None,
) -> Tensor:
    """Drop-in for ``nvdiffrast.torch.texture`` (2D textures, no prebuilt ``mip``).

    tex: (B or 1, Ht, Wt, C); uv: (B, H, W, 2); uv_da: (B, H, W, 4) optional;
    mip_level_bias: (B, H, W) optional. Returns (B, H, W, C).
    """
    if mip is not None:
        raise NotImplementedError("oneova_raster: prebuilt mip stacks are not implemented")
    if boundary_mode == "cube":
        raise NotImplementedError("oneova_raster: cube map textures are not implemented")
    if boundary_mode not in _BOUNDARIES:
        raise ValueError(f"unknown boundary_mode {boundary_mode!r}")
    if filter_mode == "auto":
        has_lod = uv_da is not None or mip_level_bias is not None
        filter_mode = "linear-mipmap-linear" if has_lod else "linear"
    if filter_mode not in _FILTERS:
        raise ValueError(f"unknown filter_mode {filter_mode!r}")
    if tex.dim() != 4 or uv.dim() != 4 or uv.shape[-1] != 2:
        raise ValueError("tex must be (B,H,W,C) and uv (B,H,W,2)")
    bsz, h, w, _ = uv.shape
    if tex.shape[0] not in (1, bsz):
        raise ValueError("tex batch must be 1 or match uv")

    flat_uv = uv.reshape(-1, 2)
    b = torch.arange(bsz, device=uv.device).repeat_interleave(h * w)
    nc = tex.shape[-1]

    mipmapped = filter_mode.startswith("linear-mipmap")
    if not mipmapped:
        out = _sample(tex, b, flat_uv, filter_mode == "linear", boundary_mode)
        return out.view(bsz, h, w, nc)

    if uv_da is None and mip_level_bias is None:
        raise ValueError("mipmap filtering needs uv_da or mip_level_bias")
    levels = build_mips(tex, max_mip_level)
    top = len(levels) - 1
    lod = torch.zeros((bsz, h, w), dtype=torch.float32, device=uv.device)
    if uv_da is not None:
        lod = lod + _lod(uv_da.to(torch.float32), tex.shape[1], tex.shape[2])
    if mip_level_bias is not None:
        lod = lod + mip_level_bias.reshape(bsz, h, w)
    lod = lod.clamp(0, top).reshape(-1)

    if filter_mode == "linear-mipmap-nearest":
        lvl = torch.floor(lod.detach() + 0.5).to(torch.int64)
        weights = [(k, (lvl == k).to(tex.dtype)) for k in range(top + 1)]
    else:
        l0 = torch.floor(lod.detach()).to(torch.int64).clamp(max=top)
        frac = (lod - l0.to(lod.dtype)).to(tex.dtype)
        weights = []
        for k in range(top + 1):
            wk = torch.where(l0 == k, 1 - frac, torch.zeros_like(frac))
            if k > 0:
                wk = wk + torch.where(l0 == k - 1, frac, torch.zeros_like(frac))
            weights.append((k, wk))

    out = torch.zeros((flat_uv.shape[0], nc), dtype=tex.dtype, device=tex.device)
    for k, wk in weights:
        m = torch.nonzero(wk.detach() != 0, as_tuple=True)[0]
        if m.numel() == 0:
            continue
        s = _sample(levels[k], b[m], flat_uv[m], True, boundary_mode)
        out.index_put_((m,), s * wk[m, None], accumulate=True)
    return out.view(bsz, h, w, nc)
