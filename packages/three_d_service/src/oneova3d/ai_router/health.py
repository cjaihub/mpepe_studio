"""Per-provider health: circuit breaker + observed latency/success statistics."""

from __future__ import annotations

import enum
import time
from collections.abc import Callable
from dataclasses import dataclass, field


class BreakerState(enum.StrEnum):
    CLOSED = "closed"
    OPEN = "open"
    HALF_OPEN = "half_open"


@dataclass
class ProviderHealth:
    failure_threshold: int = 3
    cooldown_s: float = 30.0
    ewma_alpha: float = 0.2

    state: BreakerState = BreakerState.CLOSED
    consecutive_failures: int = 0
    opened_at: float = 0.0
    half_open_in_flight: bool = False
    successes: int = 0
    failures: int = 0
    latency_ewma_ms: float | None = None
    last_error: str | None = None
    manual_disabled: bool = False
    clock: Callable[[], float] = field(default=time.monotonic, repr=False)

    def available(self) -> bool:
        if self.manual_disabled:
            return False
        if self.state == BreakerState.OPEN:
            if self.clock() - self.opened_at >= self.cooldown_s:
                self.state = BreakerState.HALF_OPEN
                self.half_open_in_flight = False
            else:
                return False
        if self.state == BreakerState.HALF_OPEN:
            return not self.half_open_in_flight
        return True

    def on_attempt(self) -> None:
        if self.state == BreakerState.HALF_OPEN:
            self.half_open_in_flight = True

    def record_success(self, latency_ms: float) -> None:
        self.successes += 1
        self.consecutive_failures = 0
        self.state = BreakerState.CLOSED
        self.half_open_in_flight = False
        self.latency_ewma_ms = (
            latency_ms
            if self.latency_ewma_ms is None
            else self.ewma_alpha * latency_ms + (1 - self.ewma_alpha) * self.latency_ewma_ms
        )

    def record_failure(self, error: str) -> None:
        self.failures += 1
        self.consecutive_failures += 1
        self.last_error = error[:300]
        self.half_open_in_flight = False
        if self.state == BreakerState.HALF_OPEN or self.consecutive_failures >= self.failure_threshold:
            self.state = BreakerState.OPEN
            self.opened_at = self.clock()

    def success_rate(self, prior: float = 0.9, prior_weight: int = 5) -> float:
        """Bayesian-smoothed so a single early failure doesn't bury a provider."""
        total = self.successes + self.failures
        return (self.successes + prior * prior_weight) / (total + prior_weight)

    def snapshot(self) -> dict:
        return {
            "state": self.state.value,
            "successes": self.successes,
            "failures": self.failures,
            "success_rate": round(self.success_rate(), 4),
            "latency_ewma_ms": round(self.latency_ewma_ms, 1) if self.latency_ewma_ms else None,
            "last_error": self.last_error,
            "manual_disabled": self.manual_disabled,
        }
