"""Provider contract for the AI Router.

A *provider* is one configured instance of an *adapter* (e.g. the adapter
`openrouter_chat` configured with model X is provider `openrouter-gemini-flash`).
Providers are declared in providers.yaml, so adding/removing/re-weighting a
provider never changes application code. A new adapter type registers itself
with `@register_adapter` or is loaded by dotted path (`package.module:Class`).
"""

from __future__ import annotations

import enum
import importlib
import os
import re
from abc import ABC, abstractmethod
from dataclasses import dataclass, field
from typing import Any, ClassVar, Literal

from pydantic import BaseModel, Field

from ..ports import BlobStorage


class Capability(enum.StrEnum):
    PRODUCT_UNDERSTANDING = "product_understanding"
    DESCRIPTION_GENERATION = "description_generation"
    TRANSLATION = "translation"
    IMAGE_ANALYSIS = "image_analysis"
    IMAGE_TO_3D = "image_to_3d"
    MESH_REPAIR = "mesh_repair"
    MESH_OPTIMIZATION = "mesh_optimization"
    TEXTURE_ENHANCEMENT = "texture_enhancement"
    QUALITY_VERIFICATION = "quality_verification"
    CONTENT_MODERATION = "content_moderation"
    FORMAT_CONVERSION = "format_conversion"
    PREVIEW_RENDER = "preview_render"
    # Live scan (docs/shops3d/live-scan/contract.md §3)
    DEFECT_DETECTION = "defect_detection"  # vision LLM: keyframes → defect boxes per frame
    SCAN_MASKS = "scan_masks"  # self-hosted BiRefNet cut-outs
    SCAN_RECONSTRUCT = "scan_reconstruct"  # self-hosted camera path (COLMAP/GLOMAP) + gsplat splat
    SCAN_MESH = "scan_mesh"  # self-hosted TSDF mesh, projective texture from real frames, gap fill
    PROJECT_POINTS = "project_points"  # self-hosted: image points → surface hits on the mesh


class CostModel(BaseModel):
    per_call_usd: float = 0.0
    per_unit_usd: float = 0.0
    unit: Literal["call", "image", "1k_tokens", "gpu_second", "mb"] = "call"
    typical_units: float = 1.0  # used for estimates before the call


class ProviderSpec(BaseModel):
    id: str = Field(pattern=r"^[a-z0-9][a-z0-9_.-]{1,63}$")
    adapter: str
    capabilities: list[Capability]
    enabled: bool = True
    regions: list[str] = Field(default_factory=lambda: ["*"])  # data-residency allow list
    cost: CostModel = Field(default_factory=CostModel)
    expected_latency_ms: int = 5_000
    quality: float = Field(default=0.7, ge=0, le=1)
    priority: int = Field(default=0, ge=-100, le=100)
    timeout_s: float = 60
    max_concurrency: int = 8
    config: dict[str, Any] = Field(default_factory=dict)

    def serves_region(self, region: str | None) -> bool:
        return region is None or "*" in self.regions or region in self.regions


class RoutingPolicy(BaseModel):
    strategy: Literal["balanced", "cheapest", "fastest", "best_quality"] = "balanced"
    region: str | None = None
    min_quality: float = 0.0
    max_cost_usd: float | None = None
    max_attempts: int = Field(default=3, ge=1, le=10)
    exclude: frozenset[str] = frozenset()


class AIRequest(BaseModel):
    capability: Capability
    payload: dict[str, Any] = Field(default_factory=dict)
    input_keys: list[str] = Field(default_factory=list)  # blob keys (images, meshes)
    output_prefix: str | None = None  # where binary outputs must be written
    units: float | None = None  # e.g. number of images, for cost estimates
    policy: RoutingPolicy = Field(default_factory=RoutingPolicy)
    trace_id: str | None = None
    # Set by the pipeline: lets async providers report completion to /api/v1/webhooks/ai.
    callback: dict[str, str] | None = None


class AIResult(BaseModel):
    provider_id: str
    output: dict[str, Any] = Field(default_factory=dict)
    output_keys: dict[str, Any] = Field(default_factory=dict)  # name -> blob key (or list of keys)
    cost_usd: float = 0.0
    latency_ms: int = 0
    units: float | None = None


@dataclass
class ProviderContext:
    storage: BlobStorage
    http_timeout_s: float = 60
    extras: dict[str, Any] = field(default_factory=dict)


class Provider(ABC):
    adapter: ClassVar[str]

    def __init__(self, spec: ProviderSpec, ctx: ProviderContext):
        self.spec = spec
        self.ctx = ctx

    @property
    def id(self) -> str:
        return self.spec.id

    def supports(self, capability: Capability) -> bool:
        return capability in self.spec.capabilities

    def estimate_cost(self, req: AIRequest) -> float:
        units = req.units if req.units is not None else self.spec.cost.typical_units
        return self.spec.cost.per_call_usd + self.spec.cost.per_unit_usd * units

    def is_configured(self) -> bool:
        """False when required secrets/endpoints are missing — the router then skips it."""
        return True

    async def health_check(self) -> bool:
        return self.is_configured()

    @abstractmethod
    async def invoke(self, req: AIRequest) -> AIResult: ...

    async def aclose(self) -> None:  # noqa: B027 — optional hook
        pass


_ADAPTERS: dict[str, type[Provider]] = {}


def register_adapter(name: str):
    def deco(cls: type[Provider]) -> type[Provider]:
        cls.adapter = name
        _ADAPTERS[name] = cls
        return cls

    return deco


def resolve_adapter(name: str) -> type[Provider]:
    if name in _ADAPTERS:
        return _ADAPTERS[name]
    if ":" in name:  # dotted path plug-in, e.g. "oneova_extra.adapters:MyAdapter"
        module, _, attr = name.partition(":")
        cls = getattr(importlib.import_module(module), attr)
        if not (isinstance(cls, type) and issubclass(cls, Provider)):
            raise TypeError(f"{name} is not a Provider")
        return cls
    raise KeyError(f"Unknown provider adapter '{name}'")


_ENV_RE = re.compile(r"\$\{([A-Z0-9_]+)(?::-([^}]*))?\}")


def interpolate_env(value: Any) -> Any:
    """Replace ${VAR} / ${VAR:-default} in config values. Secrets stay in env/Secret Manager."""
    if isinstance(value, str):
        return _ENV_RE.sub(lambda m: os.environ.get(m.group(1), m.group(2) or ""), value)
    if isinstance(value, dict):
        return {k: interpolate_env(v) for k, v in value.items()}
    if isinstance(value, list):
        return [interpolate_env(v) for v in value]
    return value
