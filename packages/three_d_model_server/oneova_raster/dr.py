# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Oneova
"""The module that ``import nvdiffrast.torch as dr`` resolves to after ``install()``.

Implemented: RasterizeCudaContext, RasterizeGLContext, rasterize, interpolate, texture,
get_log_level, set_log_level. Everything else raises a clear error when used.
"""

from __future__ import annotations

from typing import Any, NoReturn

from ._raster import interpolate, rasterize
from ._texture import texture

__oneova_raster__ = True

__all__ = [
    "RasterizeCudaContext",
    "RasterizeGLContext",
    "rasterize",
    "interpolate",
    "texture",
    "get_log_level",
    "set_log_level",
    "antialias",
    "antialias_construct_topology_hash",
    "texture_construct_mip",
    "DepthPeeler",
]


class RasterizeCudaContext:
    """Placeholder context; the PyTorch rasterizer needs no state."""

    def __init__(self, device: Any = None, **_: Any) -> None:
        self.device = device
        self.output_db = True


class RasterizeGLContext(RasterizeCudaContext):
    def __init__(self, output_db: bool = True, mode: str = "automatic", device: Any = None) -> None:
        super().__init__(device=device)
        self.output_db = output_db


_log_level = 1


def get_log_level() -> int:
    return _log_level


def set_log_level(level: int) -> None:
    global _log_level
    _log_level = int(level)


def _missing(name: str) -> NoReturn:
    raise NotImplementedError(
        f"oneova_raster: nvdiffrast.torch.{name} is not implemented by Oneova's MIT "
        "replacement (only rasterize, interpolate and texture are). This call is on a "
        "preview/render path, not the GLB export path; avoid it or add it to oneova_raster."
    )


def antialias(*_: Any, **__: Any) -> NoReturn:
    _missing("antialias")


def antialias_construct_topology_hash(*_: Any, **__: Any) -> NoReturn:
    _missing("antialias_construct_topology_hash")


def texture_construct_mip(*_: Any, **__: Any) -> NoReturn:
    _missing("texture_construct_mip")


class DepthPeeler:
    def __init__(self, *_: Any, **__: Any) -> None:
        _missing("DepthPeeler")


def __getattr__(name: str) -> NoReturn:
    raise AttributeError(
        f"oneova_raster: nvdiffrast.torch.{name} does not exist in Oneova's MIT "
        "replacement for nvdiffrast"
    )
