"""FastAPI dependencies: authentication, rate limiting, concurrency headers."""

from __future__ import annotations

import re
from typing import Annotated

from fastapi import Depends, Header, Path, Request

from ..container import Container
from ..domain.errors import InvalidInput, PermissionDenied, RateLimited, Unauthenticated
from ..domain.models import Principal, Role

PRODUCT_ID = r"^[A-Za-z0-9_-]{1,128}$"
ProductId = Annotated[str, Path(pattern=PRODUCT_ID)]
VersionId = Annotated[str, Path(pattern=r"^ver_[a-f0-9]{24}$")]
JobId = Annotated[str, Path(pattern=r"^job_[a-f0-9]{24}$")]
ScanId = Annotated[str, Path(pattern=r"^s_[a-f0-9]{20}$")]


def container(request: Request) -> Container:
    return request.app.state.container


def _bearer(request: Request) -> str:
    header = request.headers.get("authorization", "")
    scheme, _, token = header.partition(" ")
    if scheme.lower() != "bearer" or not token:
        raise Unauthenticated("Missing bearer token")
    return token


async def principal(request: Request, c: Annotated[Container, Depends(container)]) -> Principal:
    if c.gateway_verifier is not None:  # production: only Oneova's callable functions reach the API
        p = await c.gateway_verifier.verify(_bearer(request), request.headers)
    else:
        p = await c.token_verifier.verify(_bearer(request))
    request.state.principal = p
    return p


async def service_principal(request: Request, c: Annotated[Container, Depends(container)]) -> Principal:
    token = _bearer(request)
    if c.push_verifier is not None:
        return await c.push_verifier.verify(token)
    p = await c.token_verifier.verify(token)
    if not (p.has(Role.SERVICE) or p.is_admin):
        raise PermissionDenied("Workers only")
    return p


def rate_limit(kind: str):
    """kind: generate | write | read — limits per user per window (config driven)."""

    async def dep(request: Request, p: Annotated[Principal, Depends(principal)],
                  c: Annotated[Container, Depends(container)]) -> Principal:
        s = c.settings
        limit, window, limiter = {
            "generate": (s.rl_generate_per_hour, 3600, c.rate_limiter),
            "ai": (s.rl_ai_per_hour, 3600, c.rate_limiter),
            "write": (s.rl_write_per_minute, 60, c.rate_limiter),
            "read": (s.rl_read_per_minute, 60, c.read_rate_limiter),
        }[kind]
        if p.is_admin:
            limit *= 10
        allowed, retry = await limiter.hit(f"{kind}:{p.uid}", limit, window)
        if not allowed:
            raise RateLimited("Too many requests; slow down a little", retry_after_s=retry)
        return p

    return dep


_IF_MATCH = re.compile(r'^(?:W/)?"?(\d+)"?$')


def if_match(if_match: Annotated[str | None, Header(alias="If-Match")] = None) -> int | None:
    if if_match is None:
        return None
    m = _IF_MATCH.match(if_match.strip())
    if not m:
        raise InvalidInput("If-Match must be the model revision, e.g. \"7\"")
    return int(m.group(1))


def idempotency_key(key: Annotated[str | None, Header(alias="Idempotency-Key")] = None) -> str | None:
    if key is not None and not re.fullmatch(r"[A-Za-z0-9_-]{8,80}", key):
        raise InvalidInput("Idempotency-Key must be 8-80 URL-safe characters")
    return key


C = Annotated[Container, Depends(container)]
Reader = Annotated[Principal, Depends(rate_limit("read"))]
Writer = Annotated[Principal, Depends(rate_limit("write"))]
Generator = Annotated[Principal, Depends(rate_limit("generate"))]
AiCaller = Annotated[Principal, Depends(rate_limit("ai"))]
Service = Annotated[Principal, Depends(service_principal)]
IfMatch = Annotated[int | None, Depends(if_match)]
IdemKey = Annotated[str | None, Depends(idempotency_key)]
