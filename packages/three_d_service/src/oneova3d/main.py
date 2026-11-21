"""ASGI app factory. The same image runs as the API service and as the light/heavy workers
(OVA3D_ROLE selects which routes are exposed)."""

from __future__ import annotations

import hmac
import logging
import os
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, Response
from prometheus_client import CONTENT_TYPE_LATEST, generate_latest

from . import __version__
from .api.routes import api, internal
from .api.routes_platform import admin, ai, scheduler, webhooks
from .config import Settings, get_settings
from .container import Container, build_container
from .domain.errors import DomainError, RateLimited
from .observability import metrics
from .observability.logging import configure_logging, trace_ctx

log = logging.getLogger("oneova3d")


def _error(status: int, code: str, message: str, details: dict | None = None, headers=None) -> JSONResponse:
    return JSONResponse({"error": {"code": code, "message": message, "details": details or {}}},
                        status_code=status, headers=headers)


def _library_router():
    """3D library routes (workstream F: api/routes_library.py), once that module is merged."""
    try:
        from .api.routes_library import library_api
    except ImportError:
        return None
    return library_api


def create_app(settings: Settings | None = None, container: Container | None = None) -> FastAPI:
    settings = settings or get_settings()
    configure_logging(settings.log_level, settings.project_id, settings.json_logs)
    role = os.environ.get("OVA3D_ROLE", "all")  # api | worker | all

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        app.state.container = container or build_container(settings)
        log.info("started", extra={"role": role, "env": settings.env, "version": __version__})
        yield
        await app.state.container.aclose()

    app = FastAPI(
        title="Oneova 3D Intelligence Service", version=__version__, lifespan=lifespan,
        docs_url=None if settings.env == "production" else "/docs",
        redoc_url=None, openapi_url=None if settings.env == "production" else "/openapi.json",
    )
    if container is not None:
        app.state.container = container
    if role in ("api", "all"):
        app.include_router(api)
        app.include_router(ai)
        app.include_router(admin)
        library_api = _library_router()
        if library_api is not None:
            app.include_router(library_api)
    app.include_router(webhooks)  # storage events & AI callbacks are also served by the light worker
    app.include_router(internal)
    app.include_router(scheduler)
    app.add_middleware(
        CORSMiddleware, allow_origins=settings.cors_origins, allow_credentials=False,
        allow_methods=["GET", "POST", "PATCH", "DELETE"],
        allow_headers=["Authorization", "Content-Type", "If-Match", "Idempotency-Key"],
        expose_headers=["ETag", "Location", "Retry-After"],
    )

    @app.middleware("http")
    async def guard(request: Request, call_next):
        started = time.perf_counter()
        trace = request.headers.get("x-cloud-trace-context", "").split("/")[0] or None
        token = trace_ctx.set(trace)
        try:
            length = request.headers.get("content-length")
            if length and length.isdigit() and int(length) > settings.max_request_bytes:
                return _error(413, "payload_too_large", "Request body too large")
            response = await call_next(request)
        finally:
            trace_ctx.reset(token)
        route = request.scope.get("route")
        metrics.HTTP_LATENCY.labels(request.method, getattr(route, "path", "unmatched"),
                                    str(response.status_code)).observe(time.perf_counter() - started)
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        response.headers.setdefault("X-Frame-Options", "DENY")
        response.headers.setdefault("Referrer-Policy", "no-referrer")
        response.headers.setdefault("Strict-Transport-Security", "max-age=63072000; includeSubDomains")
        response.headers.setdefault("Cache-Control", "no-store")
        return response

    @app.exception_handler(DomainError)
    async def domain_error(request: Request, exc: DomainError):
        headers = {"Retry-After": str(exc.retry_after_s)} if isinstance(exc, RateLimited) else None
        if exc.http_status >= 500:
            log.warning("domain error", extra={"code": exc.code, "error": exc.message, "path": request.url.path})
        return _error(exc.http_status, exc.code, exc.message, exc.details, headers)

    @app.exception_handler(RequestValidationError)
    async def validation_error(request: Request, exc: RequestValidationError):
        details = [{"loc": list(e["loc"]), "msg": e["msg"]} for e in exc.errors()][:20]
        return _error(422, "invalid_input", "Some fields are invalid", {"errors": details})

    @app.exception_handler(Exception)
    async def unhandled(request: Request, exc: Exception):
        log.exception("unhandled error", extra={"path": request.url.path})
        return _error(500, "internal_error", "Something went wrong on our side")

    @app.get("/healthz", include_in_schema=False)
    async def healthz():
        return {"ok": True, "version": __version__}

    @app.get("/readyz", include_in_schema=False)
    async def readyz(request: Request):
        c: Container = request.app.state.container
        return {"ok": True, "providers": sum(1 for p in c.deps.router.providers if p.is_configured())}

    @app.get("/metrics", include_in_schema=False)
    async def prometheus(request: Request):
        token = settings.metrics_token.get_secret_value() if settings.metrics_token else None
        if token:
            supplied = request.headers.get("authorization", "").removeprefix("Bearer ")
            if not hmac.compare_digest(supplied, token):
                return _error(401, "unauthenticated", "Metrics token required")
        elif settings.is_prod_like:
            return _error(404, "not_found", "Not found")
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    return app


def app() -> FastAPI:  # uvicorn --factory oneova3d.main:app
    return create_app()
