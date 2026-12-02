"""Provider-agnostic AI Router.

For every request the router:
  1. filters providers by capability, enabled flag, configuration, region,
     minimum quality, cost ceiling and circuit-breaker health;
  2. scores the rest using cost, speed, quality (× observed success rate)
     and priority, weighted by the request's strategy;
  3. calls the best one, falling back to the next on retryable errors;
  4. records latency/outcome so future routing adapts.
"""

from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import Iterable
from pathlib import Path
from typing import Any

import yaml

from ..domain.errors import AwaitingCallback, NoProviderAvailable, ProviderError
from ..observability import metrics
from .base import (
    AIRequest,
    AIResult,
    Capability,
    Provider,
    ProviderContext,
    ProviderSpec,
    RoutingPolicy,
    interpolate_env,
    resolve_adapter,
)
from .health import ProviderHealth

log = logging.getLogger(__name__)

# (cost, latency, quality, priority) weights per strategy
_WEIGHTS: dict[str, tuple[float, float, float, float]] = {
    "balanced": (0.35, 0.25, 0.35, 0.05),
    "cheapest": (0.70, 0.10, 0.15, 0.05),
    "fastest": (0.10, 0.70, 0.15, 0.05),
    "best_quality": (0.10, 0.10, 0.75, 0.05),
}


class AIRouter:
    def __init__(self, providers: Iterable[Provider], *, failure_threshold: int = 3, cooldown_s: float = 30):
        self._providers: dict[str, Provider] = {}
        self._health: dict[str, ProviderHealth] = {}
        self._semaphores: dict[str, asyncio.Semaphore] = {}
        self._failure_threshold = failure_threshold
        self._cooldown_s = cooldown_s
        for p in providers:
            self.add(p)

    # ── Registry management (runtime add/remove, no code change) ──────────
    def add(self, provider: Provider) -> None:
        self._providers[provider.id] = provider
        self._health.setdefault(
            provider.id, ProviderHealth(failure_threshold=self._failure_threshold, cooldown_s=self._cooldown_s)
        )
        self._semaphores[provider.id] = asyncio.Semaphore(provider.spec.max_concurrency)

    def remove(self, provider_id: str) -> None:
        self._providers.pop(provider_id, None)
        self._semaphores.pop(provider_id, None)

    def set_disabled(self, provider_id: str, disabled: bool) -> None:
        self._health[provider_id].manual_disabled = disabled

    def get(self, provider_id: str) -> Provider | None:
        return self._providers.get(provider_id)

    @property
    def providers(self) -> list[Provider]:
        return list(self._providers.values())

    def health(self, provider_id: str) -> ProviderHealth:
        return self._health[provider_id]

    # ── Selection ────────────────────────────────────────────────────────
    def candidates(self, capability: Capability, policy: RoutingPolicy, req: AIRequest | None = None) -> list[Provider]:
        req = req or AIRequest(capability=capability, policy=policy)
        eligible: list[Provider] = []
        for p in self._providers.values():
            s = p.spec
            if not (s.enabled and p.supports(capability) and p.is_configured()):
                continue
            if p.id in policy.exclude or not s.serves_region(policy.region):
                continue
            if s.quality < policy.min_quality:
                continue
            if policy.max_cost_usd is not None and p.estimate_cost(req) > policy.max_cost_usd:
                continue
            if not self._health[p.id].available():
                continue
            eligible.append(p)
        return self._rank(eligible, policy, req)

    def _rank(self, providers: list[Provider], policy: RoutingPolicy, req: AIRequest) -> list[Provider]:
        if len(providers) <= 1:
            return providers
        wc, wl, wq, wp = _WEIGHTS[policy.strategy]
        costs = {p.id: p.estimate_cost(req) for p in providers}
        lats = {p.id: self._health[p.id].latency_ewma_ms or float(p.spec.expected_latency_ms) for p in providers}

        def norm(v: float, values: Iterable[float]) -> float:
            vals = list(values)
            lo, hi = min(vals), max(vals)
            return 0.0 if hi == lo else (v - lo) / (hi - lo)

        def score(p: Provider) -> float:
            quality = p.spec.quality * self._health[p.id].success_rate()
            return (
                wc * (1 - norm(costs[p.id], costs.values()))
                + wl * (1 - norm(lats[p.id], lats.values()))
                + wq * quality
                + wp * (p.spec.priority + 100) / 200
            )

        return sorted(providers, key=score, reverse=True)

    def estimate(
        self, capability: Capability, policy: RoutingPolicy | None = None, units: float | None = None
    ) -> float:
        """Estimated cost of the provider the router would pick now (0 if none)."""
        policy = policy or RoutingPolicy()
        req = AIRequest(capability=capability, policy=policy, units=units)
        ranked = self.candidates(capability, policy, req)
        return ranked[0].estimate_cost(req) if ranked else 0.0

    def available(self, capability: Capability, policy: RoutingPolicy | None = None) -> bool:
        return bool(self.candidates(capability, policy or RoutingPolicy()))

    # ── Execution ────────────────────────────────────────────────────────
    async def route(self, req: AIRequest) -> AIResult:
        ranked = self.candidates(req.capability, req.policy, req)
        if not ranked:
            raise NoProviderAvailable(f"No healthy provider for {req.capability.value}")
        errors: list[str] = []
        for provider in ranked[: req.policy.max_attempts]:
            health = self._health[provider.id]
            if not health.available():
                continue
            health.on_attempt()
            started = time.perf_counter()
            try:
                async with self._semaphores[provider.id]:
                    result = await asyncio.wait_for(provider.invoke(req), timeout=provider.spec.timeout_s)
            except AwaitingCallback:
                health.record_success((time.perf_counter() - started) * 1000)  # accepted ≠ failed
                metrics.PROVIDER_CALLS.labels(provider.id, req.capability.value, "accepted").inc()
                raise
            except (ProviderError, TimeoutError, OSError) as e:
                latency = (time.perf_counter() - started) * 1000
                retryable = getattr(e, "retryable", True)
                msg = f"{type(e).__name__}: {e}"
                health.record_failure(msg)
                metrics.PROVIDER_CALLS.labels(provider.id, req.capability.value, "error").inc()
                metrics.PROVIDER_LATENCY.labels(provider.id, req.capability.value).observe(latency / 1000)
                log.warning(
                    "provider call failed",
                    extra={"provider": provider.id, "capability": req.capability.value, "error": msg,
                           "retryable": retryable, "trace_id": req.trace_id},
                )
                errors.append(f"{provider.id}: {msg}")
                if not retryable:
                    raise
                continue
            latency = (time.perf_counter() - started) * 1000
            health.record_success(latency)
            result.latency_ms = int(latency)
            result.provider_id = provider.id
            metrics.PROVIDER_CALLS.labels(provider.id, req.capability.value, "ok").inc()
            metrics.PROVIDER_LATENCY.labels(provider.id, req.capability.value).observe(latency / 1000)
            metrics.PROVIDER_COST.labels(provider.id, req.capability.value).inc(result.cost_usd)
            return result
        raise ProviderError(
            f"All providers failed for {req.capability.value}", retryable=True, details={"attempts": errors}
        )

    async def run_health_checks(self) -> dict[str, bool]:
        async def one(p: Provider) -> tuple[str, bool]:
            try:
                ok = await asyncio.wait_for(p.health_check(), timeout=10)
            except Exception:  # noqa: BLE001 — any failure means unhealthy
                ok = False
            if not ok:
                self._health[p.id].record_failure("health check failed")
            return p.id, ok

        return dict(await asyncio.gather(*(one(p) for p in self._providers.values())))

    def snapshot(self) -> list[dict[str, Any]]:
        return [
            {
                "id": p.id,
                "adapter": p.spec.adapter,
                "capabilities": [c.value for c in p.spec.capabilities],
                "enabled": p.spec.enabled,
                "configured": p.is_configured(),
                "regions": p.spec.regions,
                "quality": p.spec.quality,
                "priority": p.spec.priority,
                **self._health[p.id].snapshot(),
            }
            for p in self._providers.values()
        ]

    async def aclose(self) -> None:
        await asyncio.gather(*(p.aclose() for p in self._providers.values()), return_exceptions=True)


def load_specs(path: str | Path) -> list[ProviderSpec]:
    raw = yaml.safe_load(Path(path).read_text()) or {}
    return [ProviderSpec.model_validate(interpolate_env(item)) for item in raw.get("providers", [])]


def build_router(specs: list[ProviderSpec], ctx: ProviderContext, **kw: Any) -> AIRouter:
    from . import providers as _builtin  # noqa: F401 — registers built-in adapters

    built: list[Provider] = []
    for spec in specs:
        cls = resolve_adapter(spec.adapter)
        built.append(cls(spec, ctx))
    return AIRouter(built, **kw)
