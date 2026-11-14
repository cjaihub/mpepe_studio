"""Domain errors. The API layer maps each to an HTTP status in one place."""

from __future__ import annotations

from typing import Any


class DomainError(Exception):
    code = "internal_error"
    http_status = 500
    retryable = False

    def __init__(self, message: str, *, details: dict[str, Any] | None = None, code: str | None = None):
        super().__init__(message)
        self.message = message
        self.details = details or {}
        if code:
            self.code = code


class NotFound(DomainError):
    code = "not_found"
    http_status = 404


class PermissionDenied(DomainError):
    code = "permission_denied"
    http_status = 403


class Unauthenticated(DomainError):
    code = "unauthenticated"
    http_status = 401


class InvalidInput(DomainError):
    code = "invalid_input"
    http_status = 422


class Conflict(DomainError):
    code = "conflict"
    http_status = 409


class PreconditionRequired(DomainError):
    code = "precondition_required"
    http_status = 428


class QualityGateFailed(Conflict):
    code = "quality_gate_failed"


class RateLimited(DomainError):
    code = "rate_limited"
    http_status = 429

    def __init__(self, message: str, retry_after_s: int, **kw: Any):
        super().__init__(message, **kw)
        self.retry_after_s = retry_after_s


class EntitlementRequired(DomainError):
    code = "entitlement_required"
    http_status = 402


class BudgetExhausted(DomainError):
    code = "budget_exhausted"
    http_status = 503
    retryable = True


class UnsafeContent(DomainError):
    code = "unsafe_content"
    http_status = 422


class ProviderError(DomainError):
    """Raised by AI providers. `retryable` decides whether the router falls back."""

    code = "provider_error"
    http_status = 502

    def __init__(self, message: str, *, retryable: bool = True, **kw: Any):
        super().__init__(message, **kw)
        self.retryable = retryable


class AwaitingCallback(DomainError):
    """A provider accepted the task and will report back via POST /api/v1/webhooks/ai."""

    code = "awaiting_callback"
    http_status = 202

    def __init__(self, task_id: str, provider_id: str):
        super().__init__(f"Waiting for {provider_id} task {task_id}")
        self.task_id, self.provider_id = task_id, provider_id


class NoProviderAvailable(DomainError):
    code = "no_provider_available"
    http_status = 503
    retryable = True
