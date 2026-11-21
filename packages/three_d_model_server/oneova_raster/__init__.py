# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Oneova
"""Oneova's MIT-licensed, pure-PyTorch replacement for the nvdiffrast calls that
TRELLIS / TRELLIS.2 GLB export needs.

    import oneova_raster
    oneova_raster.install()        # before importing trellis / trellis2 / o_voxel / utils3d
    import nvdiffrast.torch as dr  # -> oneova_raster.dr
"""

from __future__ import annotations

import sys
import types

from . import dr
from ._raster import get_chunk_pixels, interpolate, rasterize, set_chunk_pixels
from ._texture import texture

__all__ = [
    "dr",
    "install",
    "uninstall",
    "is_installed",
    "rasterize",
    "interpolate",
    "texture",
    "set_chunk_pixels",
    "get_chunk_pixels",
]

__version__ = "0.1.0"


def _is_ours(mod: object) -> bool:
    return bool(getattr(mod, "__oneova_raster__", False))


def is_installed() -> bool:
    return _is_ours(sys.modules.get("nvdiffrast.torch"))


def install() -> types.ModuleType:
    """Make ``import nvdiffrast`` / ``import nvdiffrast.torch`` resolve to this package.

    Call before anything imports nvdiffrast. Raises RuntimeError if the real nvdiffrast
    was already imported in this process. Safe to call more than once.
    """
    pkg = sys.modules.get("nvdiffrast")
    sub = sys.modules.get("nvdiffrast.torch")
    if _is_ours(pkg) and _is_ours(sub):
        return dr
    if pkg is not None or sub is not None:
        raise RuntimeError(
            "oneova_raster.install(): the real nvdiffrast is already imported. Call "
            "install() before importing trellis, trellis2, o_voxel or utils3d."
        )
    shell = types.ModuleType("nvdiffrast", "Oneova MIT replacement for nvdiffrast")
    shell.__path__ = []  # type: ignore[attr-defined]  # behave as a package
    shell.__version__ = f"oneova-raster-{__version__}"  # type: ignore[attr-defined]
    shell.__oneova_raster__ = True  # type: ignore[attr-defined]
    shell.torch = dr  # type: ignore[attr-defined]
    sys.modules["nvdiffrast"] = shell
    sys.modules["nvdiffrast.torch"] = dr
    return dr


def uninstall() -> None:
    """Remove the registration (mainly for tests)."""
    for name in ("nvdiffrast.torch", "nvdiffrast"):
        if _is_ours(sys.modules.get(name)):
            del sys.modules[name]
