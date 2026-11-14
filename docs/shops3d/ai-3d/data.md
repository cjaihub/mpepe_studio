# Data, queues and storage

## Firestore schema (all server-written through the Admin SDK)

| Collection | Key | Main fields | Client access |
|---|---|---|---|
| `three_d_models` | `{productId}` | `seller_id, status (generating\|draft_ready\|published\|failed), draft_version_id, published_version_id, previous_published_version_id, latest_version_number, active_job_id, media_fingerprint, product_revision, source_media_keys[], revision` | Seller reads own |
| `three_d_models/{pid}/versions` | `{versionId}` | `number, status (draft\|published\|archived), source, parent_version_id, base_assets[], rendered_assets[], rendered_edit_hash, edit_state{materials[], lighting, camera}, quality{score, passed, checks[], tips[]}, analysis{category, mesh_stats, flags}, created_by, created_at, published_at, note` | Seller reads own |
| `three_d_jobs` | `{jobId}` | `product_id, seller_id, kind, status, plan[], stage_index, progress, attempts{}, artifacts{}, provider_calls[], cost_estimate_usd, cost_actual_usd, quota_consumed, lease_until, error, result_version_id, idempotency_key, revision` | Seller reads own (live progress) |
| `three_d_fingerprints` | `{sha256 of sorted md5s}` | `product_id, seller_id` | none |
| `three_d_phash` | `{productId}` | `seller_id, hashes[] (64-bit dHash), bands[] (4×16-bit LSH)` | none |
| `three_d_usage` | `{sellerId}_{yyyymm}` | `count` | none |
| `three_d_spend` | `{yyyymmdd}` | `usd` | none |
| `three_d_entitlements` | `{sellerId}` | `plan, monthlyGenerations, maxCostPerJobUsd, allowUsdz` (written by admin tooling) | none |
| `three_d_ratelimits` | `{bucket}_{window}` | `count, expireAt` (TTL) | none |
| `three_d_scans` | `{sha256(object key)}` | `key, generation, expireAt` (TTL 7 d): uploads already scanned clean | none |
| `three_d_audit` | auto id | `actor, action, resource, outcome, details, at` | none (export to BigQuery) |

Reads from existing modules (never writes): `products/{id}` (`sellerId`, plus
`mediaRevision`/`mediaUpdatedAt` or `images[]`) and `users/{uid}.fcmToken`. The service
writes only one existing contract: new docs in `notifications`, in the shape the app
already renders.

Rule and index changes are in `firestore.rules`, `firestore.indexes.json` and
`storage.rules` at the repo root.

## Queue architecture

```
API ──publish──▶ ova3d-light ──push(OIDC)──▶ ova3d-worker-light ─┐
                 ova3d-heavy ──push(OIDC)──▶ ova3d-worker-heavy ─┤── each stage publishes the next stage
                       │                                          │   to its pool's topic
                       └── 8 failed deliveries ─▶ compute-jobs-dead-letter (shared) ─▶ alert + replay
```

- **Storage events:** `ova3d-storage-events` (GCS notification on `shops/{uid}/products/{pid}/`) → push to
  `/api/v1/webhooks/storage` on worker-light, for early scanning.
- **Async AI tasks:** long GPU tasks can answer `202` and call back on `/api/v1/webhooks/ai`. The
  stage is parked (acked, no worker held) and re-queued by the callback, or by the 5-minute sweeper.
- **Message:** `{"job_id", "stage", "attempt"}`. Attributes `job_id` and `stage` are used for filtering and tracing.
- **Delivery:** at least once. The runner makes a stage effectively exactly once:
  a terminal job → ack; a stage ≠ `current_stage` → ack (duplicate); a held lease → retry later;
  the lease is taken through a revision-checked save.
- **Retries:** retryable errors (provider 5xx/429, timeouts, scanner down) return `503`.
  Pub/Sub then backs off from 10 s to 600 s. After `max_stage_attempts` (4) the job fails
  cleanly, the quota is refunded and the seller is notified. Non-retryable errors (bad media,
  unsafe content, invalid GLB) fail at once.
- **Timeouts:** stage lease 15 min. Pub/Sub ack deadline 600 s. The Cloud Run request timeout is 900 s.

## Storage strategy (one Firebase/GCS bucket, separated by prefix)

| Prefix | Written by | Lifetime | Served |
|---|---|---|---|
| `shops/{uid}/products/{pid}/` | Seller app (storage.rules: owner of product, type, size) | Nearline after 90 d. Kept for "regenerate" | Never public |
| `three_d/work/{jobId}/{stage}/` | Workers / model servers | Deleted after 7 d (lifecycle) | Never |
| `three_d/assets/{pid}/{sha256}.{glb\|usdz\|webp\|png}` | Workers / API | Until no version references it (GC on version delete) | Cloud CDN signed URLs, `immutable` |
| `three_d/assets/{pid}/textures/{sha256}.{ext}` | API (texture upload) | Same | Baked into GLBs |

- **Content addressing** dedupes identical outputs, makes rollbacks free and lets the CDN cache
  forever (`Cache-Control: public, max-age=31536000, immutable`). Nothing is ever overwritten.
- **Caching rule:** generation never reruns unless the seller changes the media (fingerprint) or
  the product's media revision, or explicitly asks to regenerate or improve.
- **Delivery:** published assets use Cloud CDN signed URLs (HMAC-SHA1, 24 h). Drafts and previews
  use GCS V4 signed URLs (15 min). The bucket has uniform access and public access prevention.
- **Progressive LODs:** LOD0 (100%), LOD1 (50%), LOD2 (20%), LOD3 (5%) with meshopt geometry and
  WebP textures (2048 → 256 px). The viewer starts with LOD1 when LOD0 is over 8 MB.
