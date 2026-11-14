"""Deterministic local toolchain adapters that run inside the heavy worker image.

* `gltf_transform_cli` — mesh optimization: weld, simplify per LOD, meshopt
  geometry compression, WebP texture compression and resizing
  (glTF-Transform, MIT licensed, installed in the worker image).
* `usd_converter_cli` — GLB → USDZ for iOS AR Quick Look via a configurable
  command (e.g. Blender headless or Pixar USD tooling baked into the image).

Command templates live in providers.yaml so tools can be swapped without
code changes. Placeholders: {in} {out} {ratio} {texture_size}.
"""

from __future__ import annotations

import asyncio
import hashlib
import shutil
import tempfile
from pathlib import Path

from ...domain.errors import ProviderError
from ..base import AIRequest, AIResult, Capability, Provider, register_adapter

DEFAULT_OPTIMIZE_CMD = [
    "gltf-transform", "optimize", "{in}", "{out}",
    "--compress", "meshopt",
    "--texture-compress", "webp",
    "--texture-size", "{texture_size}",
    "--simplify-ratio", "{ratio}",
]


async def _run(cmd: list[str], limit_s: float) -> None:
    proc = await asyncio.create_subprocess_exec(
        *cmd, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE
    )
    try:
        _, err = await asyncio.wait_for(proc.communicate(), timeout=limit_s)
    except TimeoutError as e:
        proc.kill()
        raise ProviderError(f"{cmd[0]} timed out", retryable=True) from e
    if proc.returncode != 0:
        raise ProviderError(f"{cmd[0]} failed ({proc.returncode}): {err.decode()[-400:]}", retryable=False)


def _fill(template: list[str], **values: object) -> list[str]:
    return [part.format(**values) for part in template]


class _CliProvider(Provider):
    def _binary(self) -> str:
        return (self.spec.config.get("command") or DEFAULT_OPTIMIZE_CMD)[0]

    def is_configured(self) -> bool:
        return shutil.which(self._binary()) is not None


@register_adapter("gltf_transform_cli")
class GltfTransformCli(_CliProvider):
    """payload: {"lod_ratios": [1.0, 0.5, 0.2, 0.05], "texture_size": 2048}
    output_keys: {"lods": [key_lod0, key_lod1, ...]}
    """

    async def invoke(self, req: AIRequest) -> AIResult:
        if req.capability != Capability.MESH_OPTIMIZATION or not req.input_keys or not req.output_prefix:
            raise ProviderError("gltf_transform_cli needs MESH_OPTIMIZATION, one input and output_prefix",
                                retryable=False)
        template = self.spec.config.get("command") or DEFAULT_OPTIMIZE_CMD
        ratios = [float(r) for r in req.payload.get("lod_ratios", [1.0, 0.5, 0.2, 0.05])]
        tex_sizes = req.payload.get("texture_sizes") or [2048, 1024, 512, 256]
        source = await self.ctx.storage.get(req.input_keys[0])
        keys: list[str] = []
        with tempfile.TemporaryDirectory(prefix="ova3d-") as tmp:
            src = Path(tmp) / "in.glb"
            src.write_bytes(source)
            for i, ratio in enumerate(ratios):
                out = Path(tmp) / f"lod{i}.glb"
                size = tex_sizes[min(i, len(tex_sizes) - 1)]
                await _run(_fill(template, **{"in": src, "out": out, "ratio": ratio, "texture_size": size}),
                           self.spec.timeout_s)
                data = out.read_bytes()
                key = f"{req.output_prefix.rstrip('/')}/lod{i}-{hashlib.sha256(data).hexdigest()[:16]}.glb"
                await self.ctx.storage.put(key, data, "model/gltf-binary")
                keys.append(key)
        return AIResult(provider_id=self.id, output_keys={"lods": keys},
                        cost_usd=self.estimate_cost(req))


@register_adapter("usd_converter_cli")
class UsdConverterCli(_CliProvider):
    """config.command e.g. ["usd_from_gltf", "{in}", "{out}"]. output_keys: {"usdz": key}."""

    def _binary(self) -> str:
        cmd = self.spec.config.get("command")
        return cmd[0] if cmd else "__unconfigured__"

    async def invoke(self, req: AIRequest) -> AIResult:
        if req.payload.get("format", "usdz") != "usdz" or not req.input_keys or not req.output_prefix:
            raise ProviderError("usd_converter_cli supports GLB→USDZ only", retryable=False)
        source = await self.ctx.storage.get(req.input_keys[0])
        with tempfile.TemporaryDirectory(prefix="ova3d-") as tmp:
            src, out = Path(tmp) / "in.glb", Path(tmp) / "out.usdz"
            src.write_bytes(source)
            await _run(_fill(self.spec.config["command"], **{"in": src, "out": out}), self.spec.timeout_s)
            data = out.read_bytes()
        key = f"{req.output_prefix.rstrip('/')}/model-{hashlib.sha256(data).hexdigest()[:16]}.usdz"
        await self.ctx.storage.put(key, data, "model/vnd.usdz+zip")
        return AIResult(provider_id=self.id, output_keys={"usdz": key}, cost_usd=self.estimate_cost(req))
