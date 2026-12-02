from __future__ import annotations

import pytest

from oneova3d.ai_router import (
    AIRequest,
    Capability,
    ProviderContext,
    ProviderSpec,
    RoutingPolicy,
    build_router,
)
from oneova3d.ai_router.health import BreakerState
from oneova3d.domain.errors import NoProviderAvailable, ProviderError
from oneova3d.infrastructure.memory import MemoryBlobStorage


def spec(id, **kw):
    data = {"id": id, "adapter": "fake", "capabilities": ["image_analysis"], **kw}
    return ProviderSpec.model_validate(data)


def router(*specs, **kw):
    return build_router(list(specs), ProviderContext(storage=MemoryBlobStorage()), **kw)


def req(**policy):
    return AIRequest(capability=Capability.IMAGE_ANALYSIS, policy=RoutingPolicy(**policy))


def test_strategy_changes_choice():
    r = router(
        spec("cheap-slow", cost={"per_call_usd": 0.001}, expected_latency_ms=60000, quality=0.6),
        spec("fast-pricey", cost={"per_call_usd": 0.05}, expected_latency_ms=1000, quality=0.7),
        spec("best", cost={"per_call_usd": 0.03}, expected_latency_ms=20000, quality=0.98),
    )
    assert r.candidates(Capability.IMAGE_ANALYSIS, RoutingPolicy(strategy="cheapest"))[0].id == "cheap-slow"
    assert r.candidates(Capability.IMAGE_ANALYSIS, RoutingPolicy(strategy="fastest"))[0].id == "fast-pricey"
    assert r.candidates(Capability.IMAGE_ANALYSIS, RoutingPolicy(strategy="best_quality"))[0].id == "best"


def test_filters_region_quality_cost_capability_and_disabled():
    r = router(
        spec("eu", regions=["europe-west1"]),
        spec("low-q", quality=0.3),
        spec("pricey", cost={"per_call_usd": 5}),
        spec("off", enabled=False),
        spec("other-cap", capabilities=["translation"]),
        spec("ok"),
    )
    ids = [p.id for p in r.candidates(Capability.IMAGE_ANALYSIS,
                                      RoutingPolicy(region="us-central1", min_quality=0.5, max_cost_usd=1))]
    assert ids == ["ok"]


async def test_fallback_on_retryable_failure_and_records_health():
    r = router(spec("flaky", quality=0.99, config={"fail_times": 1}), spec("steady", quality=0.5))
    result = await r.route(req(strategy="best_quality"))
    assert result.provider_id == "steady"
    assert r.health("flaky").failures == 1


async def test_non_retryable_error_does_not_fall_back():
    r = router(spec("bad", quality=0.99, config={"fail_times": 1, "retryable": False}), spec("steady", quality=0.5))
    with pytest.raises(ProviderError):
        await r.route(req(strategy="best_quality"))


async def test_circuit_breaker_opens_then_half_opens():
    now = [0.0]
    r = router(spec("flaky", config={"fail_times": 10}), failure_threshold=2, cooldown_s=10)
    h = r.health("flaky")
    h.clock = lambda: now[0]
    for _ in range(2):
        with pytest.raises(ProviderError):
            await r.route(req())
    assert h.state == BreakerState.OPEN
    with pytest.raises(NoProviderAvailable):
        await r.route(req())
    now[0] = 11
    assert h.available() and h.state == BreakerState.HALF_OPEN


async def test_runtime_add_remove_disable_without_code_change():
    r = router(spec("pa"))
    r.set_disabled("pa", True)
    with pytest.raises(NoProviderAvailable):
        await r.route(req())
    from oneova3d.ai_router.providers.fake import FakeProvider

    r.add(FakeProvider(spec("pb"), ProviderContext(storage=MemoryBlobStorage())))
    assert (await r.route(req())).provider_id == "pb"
    r.remove("pb")
    assert not r.available(Capability.IMAGE_ANALYSIS)


def test_unconfigured_providers_are_skipped(monkeypatch):
    monkeypatch.delenv("OPENROUTER_API_KEY", raising=False)
    from oneova3d.ai_router.base import interpolate_env

    cfg = interpolate_env({"api_key": "${OPENROUTER_API_KEY}", "model": "${M:-default-model}"})
    s = ProviderSpec(id="or", adapter="openrouter_chat", capabilities=[Capability.IMAGE_ANALYSIS], config=cfg)
    r = router(s)
    assert cfg["model"] == "default-model"
    assert r.candidates(Capability.IMAGE_ANALYSIS, RoutingPolicy()) == []


def test_production_provider_catalog_parses():
    from pathlib import Path

    from oneova3d.ai_router import load_specs

    specs = load_specs(Path(__file__).parents[1] / "config" / "providers.yaml")
    adapters = {s.adapter for s in specs}
    assert "fake" not in adapters
    # 3D capabilities are served only by self-hosted / local toolchain adapters.
    three_d = {"image_to_3d", "mesh_repair", "texture_enhancement", "preview_render", "mesh_optimization",
               "format_conversion"}
    for s in specs:
        if three_d & {c.value for c in s.capabilities}:
            assert s.adapter in {"self_hosted_3d", "gltf_transform_cli", "usd_converter_cli"}, s.id
