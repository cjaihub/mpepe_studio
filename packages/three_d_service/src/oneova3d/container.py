"""Composition root: builds adapters from Settings (dependency injection in one place)."""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

from .ai_router import AIRouter, ProviderContext, build_router, load_specs
from .application.ai_service import ProductAIService
from .application.deps import Deps
from .application.editor import EditorService
from .application.events import EventService
from .application.generation import GenerationService
from .application.pipeline import JobRunner
from .application.scans import ScanService
from .config import Settings
from .domain.models import WorkerPool
from .infrastructure import memory
from .infrastructure.media import FfmpegFrameExtractor
from .infrastructure.security import ClamdScanner, CloudCdnSigner, NoopScanner
from .ports import RateLimiter, ScanFinalized, ScanLibrary, TokenVerifier


@dataclass
class Container:
    settings: Settings
    deps: Deps
    token_verifier: TokenVerifier
    push_verifier: Any
    rate_limiter: RateLimiter
    read_rate_limiter: RateLimiter
    gateway_verifier: Any = None
    library: Any = None  # LibraryService (workstream F); api/routes_library.py reuses this instance
    generation: GenerationService = field(init=False)
    editor: EditorService = field(init=False)
    runner: JobRunner = field(init=False)
    ai: ProductAIService = field(init=False)
    events: EventService = field(init=False)
    scans: ScanService = field(init=False)

    def __post_init__(self) -> None:
        self.generation = GenerationService(self.deps)
        self.editor = EditorService(self.deps, self.generation)
        self.runner = JobRunner(self.deps)
        self.ai = ProductAIService(self.deps)
        self.events = EventService(self.deps)
        self.scans = ScanService(self.deps, self.generation)

    async def aclose(self) -> None:
        await self.deps.router.aclose()


def _providers_path(settings: Settings) -> Path:
    p = Path(settings.providers_file)
    if p.is_absolute() or p.exists():  # absolute, or relative to the working dir (/app in the image)
        return p
    return Path(__file__).resolve().parents[2] / p  # source checkout


class _LibraryScanHook(ScanLibrary):
    """Adapts workstream F's LibraryService.record_scan to the finalize port (ports.ScanLibrary)."""

    def __init__(self, service: Any):
        self.service = service

    async def on_scan_finalized(self, event: ScanFinalized) -> str | None:
        decision = await self.service.record_scan(
            event.product_id, [event.part], event.quality_passed, quality_score=event.quality_score,
            source_versions={event.part_id: event.version_id}, image_keys=list(event.keyframe_keys) or None)
        return getattr(decision, "asset_id", None) if getattr(decision, "added", False) else None


def _library_service(settings: Settings, deps: Deps) -> Any:
    """Workstream F's 3D library (application/library.py). Until it is merged, scans finalize
    without a library entry (ports.NoopScanLibrary)."""
    try:
        from .application.library import build_library_service  # type: ignore[import-not-found]
    except ImportError:
        return None
    return build_library_service(settings, deps)


def build_container(settings: Settings, router: AIRouter | None = None) -> Container:
    s = settings
    db = None
    if "firestore" in (s.repository_backend, s.rate_limit_backend):
        from google.cloud import firestore

        db = firestore.AsyncClient(project=s.project_id)

    if s.storage_backend == "gcs":
        from .infrastructure.gcp import GcsBlobStorage

        storage = GcsBlobStorage(s.bucket, s.project_id, s.signing_service_account)
    else:
        storage = memory.MemoryBlobStorage()

    # Optional: 3D Shops shows published models through products/{id}.model3dUrl (Firebase
    # download URLs). The CDN signer only speeds up the REST manifest when configured.
    cdn = None
    if s.cdn_base_url and s.cdn_key_name and s.cdn_key_secret:
        cdn = CloudCdnSigner(s.cdn_base_url, s.cdn_key_name, s.cdn_key_secret.get_secret_value())
    elif not s.is_prod_like:
        cdn = memory.MemoryCdnSigner()

    if router is None:
        specs = load_specs(_providers_path(s))
        if s.is_prod_like and any(spec.adapter == "fake" and spec.enabled for spec in specs):
            raise ValueError("The fake provider is not allowed outside development/test")
        router = build_router(specs, ProviderContext(storage=storage),
                              failure_threshold=s.breaker_failure_threshold, cooldown_s=s.breaker_cooldown_s)

    if s.repository_backend == "firestore":
        from .infrastructure import firestore as fsa
        from .infrastructure.security import FirestoreAuditLog

        pre = s.collection_prefix
        repos: dict[str, Any] = {
            "models": fsa.FirestoreModelRepository(db, pre),
            "versions": fsa.FirestoreVersionRepository(db, pre),
            "jobs": fsa.FirestoreJobRepository(db, pre),
            "fingerprints": fsa.FirestoreFingerprintRepository(db, pre),
            "usage": fsa.FirestoreUsageRepository(db, pre),
            "scans": fsa.FirestoreScanRecords(db, pre),
            "live_scans": fsa.FirestoreScanSessions(db, pre),
            "audit": FirestoreAuditLog(db, f"{pre}audit"),
            "catalog": fsa.FirestoreProductCatalog(db, s.products_collection, s.products_seller_field, s.bucket),
            "entitlements": fsa.FirestoreEntitlementPolicy(db, pre, s.default_monthly_generations,
                                                           s.default_max_cost_per_job_usd),
        }
    else:
        repos = {
            "models": memory.MemoryModelRepository(),
            "versions": memory.MemoryVersionRepository(),
            "jobs": memory.MemoryJobRepository(),
            "fingerprints": memory.MemoryFingerprintRepository(),
            "usage": memory.MemoryUsageRepository(),
            "scans": memory.MemoryScanRecords(),
            "live_scans": memory.MemoryScanSessions(),
            "audit": memory.MemoryAuditLog(),
            "catalog": memory.MemoryProductCatalog(),
            "entitlements": memory.StaticEntitlementPolicy(s.default_monthly_generations,
                                                           s.default_max_cost_per_job_usd),
        }

    if s.queue_backend == "pubsub":
        from .infrastructure.gcp import PubSubQueue

        queue = PubSubQueue(s.project_id, {WorkerPool.LIGHT: s.pubsub_topic_light,
                                           WorkerPool.HEAVY: s.pubsub_topic_heavy})
    else:
        queue = memory.MemoryQueue()

    gateway_verifier: Any = None
    if s.auth_backend == "gateway":
        from .infrastructure.gcp import GatewayVerifier

        gateway_verifier = GatewayVerifier(s.gateway_audience, s.gateway_service_account)
    if s.auth_backend in ("firebase", "gateway"):
        from .infrastructure.gcp import FirebaseNotifier, FirebaseTokenVerifier, PubSubPushVerifier

        verifier: TokenVerifier = FirebaseTokenVerifier(s.project_id)
        push_verifier: Any = PubSubPushVerifier(s.push_audience, s.push_service_account) if s.push_audience else None
        notifier = FirebaseNotifier(db, s.project_id) if db is not None else memory.MemoryNotifier()
    else:
        verifier = memory.StaticTokenVerifier(s.static_tokens)
        push_verifier = None  # dev: worker endpoint accepts static admin/service tokens
        notifier = memory.MemoryNotifier()

    scanner = ClamdScanner(s.clamd_host, s.clamd_port) if s.scanner_backend == "clamd" else NoopScanner()
    if s.rate_limit_backend == "firestore":
        from .infrastructure.firestore import FirestoreRateLimiter

        limiter: RateLimiter = FirestoreRateLimiter(db, s.collection_prefix)
    else:
        limiter = memory.MemoryRateLimiter()

    deps = Deps(settings=s, storage=storage, cdn=cdn, queue=queue, notifier=notifier, scanner=scanner,
                frames=FfmpegFrameExtractor(), router=router, **repos)
    library = _library_service(s, deps)
    if library is not None:
        deps.library = _LibraryScanHook(library)
    # Reads are high-volume: per-instance limiter + Cloud Armor at the edge keeps Firestore costs flat.
    return Container(settings=s, deps=deps, token_verifier=verifier, push_verifier=push_verifier,
                     rate_limiter=limiter, read_rate_limiter=memory.MemoryRateLimiter(),
                     gateway_verifier=gateway_verifier, library=library)
