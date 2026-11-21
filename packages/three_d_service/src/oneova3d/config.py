"""Twelve-factor configuration: everything from environment variables (prefix OVA3D_).

Secrets (OpenRouter key, CDN signing key) are mounted from Secret Manager as
env vars by Cloud Run; they are never in the image or the repo.
"""

from __future__ import annotations

from functools import lru_cache
from typing import Literal

from pydantic import Field, SecretStr, model_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="OVA3D_", env_file=".env", extra="ignore")

    env: Literal["development", "test", "staging", "production"] = "development"
    service_name: str = "oneova-3d"
    project_id: str | None = None
    region: str = "europe-west1"
    log_level: str = "INFO"
    json_logs: bool = True

    # Backends (memory = dev/test only)
    repository_backend: Literal["firestore", "memory"] = "memory"
    storage_backend: Literal["gcs", "memory"] = "memory"
    queue_backend: Literal["pubsub", "memory"] = "memory"
    auth_backend: Literal["gateway", "firebase", "static"] = "static"  # gateway = Oneova callable functions
    scanner_backend: Literal["clamd", "none"] = "none"
    rate_limit_backend: Literal["firestore", "memory"] = "memory"

    # Firestore
    collection_prefix: str = "three_d_"
    products_collection: str = "products"
    # 3D Shops product docs (products/{id}): owner is `ownerId` (older docs: userId / uid)
    products_seller_field: str = "ownerId"

    # Callable-functions gateway auth: Google OIDC token from the functions service account,
    # caller identity in X-Oneova-Uid / X-Oneova-Roles headers.
    gateway_audience: str | None = None
    gateway_service_account: str | None = None

    # Storage & delivery
    bucket: str | None = None
    # Seller photos/videos live with the product (storage.rules: shops/{uid}/products/{productId}/*)
    media_prefix_template: str = "shops/{uid}/products/{pid}/"
    assets_prefix: str = "three_d/assets"
    work_prefix: str = "three_d/work"
    previews_prefix: str = "three_d/previews"
    cdn_base_url: str | None = None  # e.g. https://3d.cdn.oneova.app
    cdn_key_name: str | None = None
    cdn_key_secret: SecretStr | None = None  # base64url key for Cloud CDN signed URLs
    signed_url_ttl_s: int = 900
    published_url_ttl_s: int = 86_400
    signing_service_account: str | None = None

    # Queue
    pubsub_topic_light: str = "ova3d-light"
    pubsub_topic_heavy: str = "ova3d-heavy"
    push_audience: str | None = None  # expected OIDC audience on Pub/Sub push
    push_service_account: str | None = None

    # Malware scanning (ClamAV sidecar)
    clamd_host: str = "127.0.0.1"
    clamd_port: int = 3310

    # AI Router
    providers_file: str = "config/providers.dev.yaml"
    breaker_failure_threshold: int = 3
    breaker_cooldown_s: float = 30

    # Upload rules
    min_images: int = 5
    max_images: int = 20
    max_image_bytes: int = 25 * 1024 * 1024
    min_image_side_px: int = 512
    max_video_bytes: int = 200 * 1024 * 1024
    video_max_frames: int = 24
    max_texture_bytes: int = 16 * 1024 * 1024

    # Pipeline
    lod_ratios: list[float] = Field(default_factory=lambda: [1.0, 0.5, 0.2, 0.05])
    max_stage_attempts: int = 4
    stage_lease_s: int = 900
    quality_threshold: float = 0.7
    max_triangles_lod0: int = 300_000
    max_glb_bytes_lod0: int = 25 * 1024 * 1024
    max_edit_glb_bytes: int = 60 * 1024 * 1024

    # Live scan (docs/shops3d/live-scan/contract.md)
    scan_min_frames: int = 60
    scan_max_frames: int = 300
    scan_min_sharp_frames: int = 45
    scan_max_frame_bytes: int = 10 * 1024 * 1024
    scan_moderation_frames: int = 12
    scan_defect_frames: int = 12
    scan_defect_min_confidence: float = 0.5
    scan_splat_iterations: int = 7000
    scan_texture_size: int = 4096
    scan_fill_threshold: float = 0.05  # gap-fill (and the "x % not filmed" badge) from 5 % unseen surface
    scan_ingest_concurrency: int = 8

    # Smart Cost Engine
    default_monthly_generations: int = 5
    default_max_cost_per_job_usd: float = 0.75
    daily_budget_usd: float = 500.0
    near_duplicate_distance: int = 6

    # Product AI endpoints (/api/v1/ai/*): image paths a caller may reference ({uid} = caller)
    ai_image_prefixes: list[str] = Field(default_factory=lambda: [
        "shops/{uid}/", "users/{uid}/files/"])

    # AI completion callbacks (async self-hosted model servers) and storage events
    ai_webhook_secret: SecretStr | None = None
    callback_timeout_s: int = 1800

    # Rate limits (per user)
    rl_ai_per_hour: int = 120
    rl_generate_per_hour: int = 20
    rl_write_per_minute: int = 120
    rl_read_per_minute: int = 600

    # HTTP
    cors_origins: list[str] = Field(default_factory=lambda: ["https://oneova.web.app"])
    max_request_bytes: int = 20 * 1024 * 1024
    metrics_token: SecretStr | None = None
    static_tokens: dict[str, str] = Field(default_factory=dict)  # dev only: token -> "uid:role,role"

    def media_prefix(self, uid: str, product_id: str) -> str:
        return self.media_prefix_template.format(uid=uid, pid=product_id)

    @property
    def is_prod_like(self) -> bool:
        return self.env in ("staging", "production")

    @model_validator(mode="after")
    def _secure_defaults(self) -> Settings:
        if self.is_prod_like:
            insecure = {
                "repository_backend": self.repository_backend == "memory",
                "storage_backend": self.storage_backend == "memory",
                "queue_backend": self.queue_backend == "memory",
                "auth_backend": self.auth_backend == "static",
                "gateway_audience": self.auth_backend == "gateway" and not self.gateway_audience,
                "gateway_service_account": self.auth_backend == "gateway" and not self.gateway_service_account,
                "scanner_backend": self.scanner_backend == "none",
                "rate_limit_backend": self.rate_limit_backend == "memory",
                "bucket": not self.bucket,
                "push_audience": not self.push_audience,
                "project_id": not self.project_id,
            }
            bad = [k for k, v in insecure.items() if v]
            if bad:
                raise ValueError(f"Insecure configuration for {self.env}: {', '.join(bad)}")
        return self


@lru_cache
def get_settings() -> Settings:
    return Settings()
