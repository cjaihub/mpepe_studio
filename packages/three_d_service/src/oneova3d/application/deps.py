"""The set of ports a use case may depend on (constructor-injected, see container.py)."""

from __future__ import annotations

from dataclasses import dataclass, field
from datetime import UTC, datetime

from ..ai_router import AIRouter
from ..config import Settings
from ..ports import (
    AuditLog,
    BlobStorage,
    CdnSigner,
    EntitlementPolicy,
    FingerprintRepository,
    FrameExtractor,
    JobQueue,
    JobRepository,
    MalwareScanner,
    ModelRepository,
    NoopScanLibrary,
    Notifier,
    ProductCatalog,
    ScanLibrary,
    ScanRecordRepository,
    ScanSessionRepository,
    UsageRepository,
    VersionRepository,
)


@dataclass
class Deps:
    settings: Settings
    models: ModelRepository
    versions: VersionRepository
    jobs: JobRepository
    fingerprints: FingerprintRepository
    usage: UsageRepository
    scans: ScanRecordRepository
    audit: AuditLog
    storage: BlobStorage
    cdn: CdnSigner | None
    queue: JobQueue
    notifier: Notifier
    catalog: ProductCatalog
    entitlements: EntitlementPolicy
    scanner: MalwareScanner
    frames: FrameExtractor
    router: AIRouter
    live_scans: ScanSessionRepository
    # Workstream F (application/library.py) plugs the 3D library in here; no-op until then.
    library: ScanLibrary = field(default_factory=NoopScanLibrary)

    @staticmethod
    def now() -> datetime:
        return datetime.now(UTC)

    def period(self) -> str:
        return self.now().strftime("%Y%m")

    def day(self) -> str:
        return self.now().strftime("%Y%m%d")
