# AI 3D & listing help API

## How the app calls it

Callables (functions/src/shops3d/model3d.ts). Errors arrive as `FirebaseFunctionsException`
with the service code in `details.code`.

| Callable | `op` / `task` | Service route |
|---|---|---|
| `model3d` | `generate` (photos default to the product's) · `job` · `retry` · `cancel` · `estimate` | `POST /3d/generate` · `GET/POST/DELETE /3d/jobs/{id}` · `GET /3d/products/{id}/estimate` |
| `model3d` | `editor` · `versions` · `save` · `materials` · `lighting` · `camera` · `texture` · `preview` · `publish` · `revert` · `deleteVersion` | the editor routes below (`texture` uses `POST /models/{pid}/textures/from-storage` with a file already in `shops/{uid}/products/{pid}/`) |
| `model3d` | `improve` · `regenerate` · `replace` · `compress` · `export` · `delete` | `POST /models/{pid}/ai/*`, `PATCH /models/{pid}` (action), `POST …/compress`, `POST …/export`, `DELETE /models/{pid}` |
| `productAi` | `analyze` · `description` · `category` · `tags` · `translate` · `moderate` | `POST /ai/{task}` |
| `model3dAdmin` | `jobs` · `health` (admins) | `GET /admin/jobs`, `GET /admin/system-health` |

Per-user limits in the callables (on top of the service's): reads 600/10 min, writes 240/10 min,
3D jobs 20/hour, listing help 120/hour. Edits pass the model `revision` (sent as `If-Match`).

The REST routes below are internal to Google Cloud: in production only the functions'
service account can invoke `ova3d-api`.

# Service routes (v1)

Base paths `/api/v1/3d`, `/api/v1/ai`, `/api/v1/admin` and `/api/v1/webhooks`. Every request sends `Authorization: Bearer <Firebase ID token>`.
Roles come from Firebase custom claims (`role: seller|admin`, `roles: [...]`, or `seller: true`).
Everyone is at least a buyer.

**Conventions**
- Errors: `{"error": {"code", "message", "details"}}`. The `message` is safe to show to sellers.
- Concurrency: the editor response carries `ETag: "<revision>"`. Every editor mutation must
  send `If-Match: "<revision>"`. A missing header returns `428`; a stale one returns `409 conflict`.
- Idempotency: `POST /generate` accepts an `Idempotency-Key` header (8–80 URL-safe characters).
- Async work returns `202` with a `job` and a `Location` header. The client follows progress
  on the Firestore doc `three_d_jobs/{job_id}`, or with `GET /jobs/{id}`.
- Rate limits per user: generate 20/hour, AI 120/hour, writes 120/min, reads 600/min. A `429` carries `Retry-After`.

| Code | HTTP | When |
|---|---|---|
| `unauthenticated` | 401 | Missing, expired or revoked token |
| `permission_denied` | 403 | Not a seller, or not the product owner |
| `not_found` | 404 | No product, model, version or job (other sellers' jobs also return 404) |
| `invalid_input` | 422 | Validation, media rules, bad texture |
| `unsafe_content` | 422 | Malware or moderation rejection |
| `conflict` | 409 | Stale `If-Match`, job already running, protected version |
| `quality_gate_failed` | 409 | Publishing a version that failed the quality check |
| `precondition_required` | 428 | `If-Match` missing |
| `entitlement_required` | 402 | Monthly generations used up, or job above the plan's per-job cost limit |
| `rate_limited` | 429 | Too many requests |
| `budget_exhausted` | 503 | Platform daily AI budget reached (kill switch) |

## Generation

### `POST /generate`: create a 3D generation job
```json
{"product_id": "p_123", "media_type": "images",
 "media_paths": ["shops/<uid>/products/p_123/1700000000.jpg", "..."], "language": "en"}
```
`media_paths` must be 5–20 images (JPEG/PNG/WebP ≤ 25 MB) or one video (MP4/MOV/WebM
≤ 200 MB, ≤ 90 s), all inside the seller's upload folder for that product.

Responses, by Smart Cost Engine decision:
- `202 {"decision": "proceed", "job": {...}, "estimate_usd": 0.07}`
- `202 {"decision": "join_active_job", "job": {...}}`: a job is already running
- `200 {"decision": "reuse_existing", "version_id": "ver_…"}`: same photos already modelled, no cost
- `200 {"decision": "clone_from", "version_id": "ver_…"}`: the seller already modelled identical photos for another product

### `GET /jobs/{jobId}`
Returns `{job_id, product_id, kind, status, plan, stage_index, progress, cost_estimate_usd,
cost_actual_usd, provider_calls[], error, result_version_id, tips[]}`.

### `POST /jobs/{jobId}/retry`
Resumes a failed or cancelled job **from the stage that failed**, so earlier stages are not
re-run or re-paid. It takes one monthly generation again (the failure refunded it). It returns
`409` for jobs that failed on the media itself (`invalid_input`, `unsafe_content`); upload new
photos for those. Jobs older than 6 days start over, because their work files have expired.

### `DELETE /jobs/{jobId}`
Cancels generation and refunds the quota.

### `GET /products/{productId}/estimate?kind=generate&images=10`
Returns `{kind, estimate_usd, monthly_generations, used_this_month}`.

## Buyer

### `GET /models/{productId}`: published manifest
```json
{"product_id": "p_123", "version_id": "ver_…", "version_number": 4, "status": "published",
 "lods": [{"lod": 0, "url": "https://3d.cdn.oneova.app/…?Expires=…&KeyName=…&Signature=…", "bytes": 2841120, "triangles": 120000}, "…"],
 "usdz": {"url": "…", "bytes": 3100000}, "poster": "…", "previews": ["…"],
 "lighting": {"preset": "studio", "exposure": 1.0, "shadow_intensity": 0.6, "environment_rotation_deg": 0},
 "camera": {"theta_deg": 30, "phi_deg": 75, "radius_pct": 105, "target": null, "fov_deg": 30},
 "quality": {"score": 0.91, "passed": true, "...": "..."}, "url_ttl_s": 86400}
```
Returns `404` when the product has no published model. The app hides "View in 3D" in that case.

## Editor (seller who owns the product, or admin)

| Method & path | Purpose | Body | Success |
|---|---|---|---|
| `GET /models/{pid}/editor` | Load the editable model | – | `200 {model, draft, assets, material_count, active_job, revision}` + `ETag` |
| `PATCH /models/{pid}` | Save edits (new draft version), **or** replace/regenerate | edits: `{materials?, lighting?, camera?, note?}` + `If-Match` · regenerate: `{"action": "regenerate"}` · replace: `{"action": "replace", "media_type", "media_paths"}` | edits `200 {revision, version}` · actions `202 {job}` (or `200` reuse) |
| `DELETE /models/{pid}` | Delete the generated model, all versions, generated assets and the 3D uploads (cancels a running job) | – | `204` |
| `POST /models/{pid}/preview` | Bake current edits into a temporary preview | – | `200` manifest (short-lived signed URLs) |
| `POST /models/{pid}/publish` | Publish the approved version | `{version_id?, override_quality? (admin)}` | `200` manifest |
| `POST /models/{pid}/revert` | Restore a previous version as a new draft | `{version_id?, publish?}` | `200 version` |
| `GET /models/{pid}/versions` | List saved versions | `?limit=50` | `200 {versions: [...]}` |
| `DELETE /models/{pid}/versions/{vid}` | Delete an old version (not live, not current draft) | – | `204` |
| `POST /models/{pid}/ai/improve` | AI repair + texture enhance + re-optimize | – | `202 {job}` |
| `POST /models/{pid}/ai/regenerate` | Rebuild from the original uploads | – | `202 {job}` (or `200` reuse) |
| `POST /models/{pid}/textures` | Upload or replace a base-colour texture (multipart `file`, `material_index`) | PNG/JPEG/WebP 64–4096 px, ≤ 16 MB | `200 {revision, version}` |
| `PATCH /models/{pid}/materials` | Edit materials | `{materials: [{index, base_color{r,g,b,a}?, metallic?, roughness?, emissive?, double_sided?}]}` | `200 {revision, version}` |
| `PATCH /models/{pid}/lighting` | Adjust preview lighting | `{lighting: {preset: studio\|neutral\|outdoor\|warm\|night, exposure 0.1–4, shadow_intensity 0–1, environment_rotation_deg}}` | `200` |
| `PATCH /models/{pid}/camera` | Save the default viewing angle | `{camera: {theta_deg, phi_deg, radius_pct, target?, fov_deg}}` | `200` |
| `POST /models/{pid}/compress` | Optimize after editing (bakes edits, new LODs) | – | `202 {job}` |
| `POST /models/{pid}/export` | Export GLB / USDZ | `{formats: ["glb","usdz"], version_id?}` | `200 {ready: true, assets}` or `202 {ready: false, job}` |

Every mutating editor call except preview, versions, delete, the AI calls, compress and export
requires `If-Match`.

## Product AI (`/api/v1/ai/*`)

All six take the same body. Calls go through the AI Router (Vertex AI / OpenRouter). Answers
are schema-checked; one bad answer is retried once on another provider, otherwise `502`.
```json
{"product_id": "p_123?", "image_paths": ["shops/<uid>/products/<pid>/…"], "title": "…", "description": "…",
 "language": "en", "target_languages": ["fr", "sw"], "categories": ["…"], "tone": "friendly|professional|premium|playful"}
```
`image_paths` (≤ 10) must be the caller's own files (`OVA3D_AI_IMAGE_PREFIXES`, default
`shops/{uid}/products/{pid}/{uid}/`, `users/{uid}/files/`, `products/{uid}/`). Seller text is passed to the
model as data, never as instructions. Response: `{"task", "result", "provider", "cost_usd"}`.

| Endpoint | Who | `result` |
|---|---|---|
| `POST /ai/analyze` | seller · needs ≥ 1 photo | `{category, attributes{}, materials[], colors[], condition, quality_issues[], suggested_title}` |
| `POST /ai/description` | seller | `{title, description, bullet_points[]}` in `language` and `tone` |
| `POST /ai/category` | seller | `{category, confidence, alternatives[]}`, restricted to `categories` when given |
| `POST /ai/tags` | seller | `{tags[]}`: ≤ 20, lowercase, deduplicated |
| `POST /ai/translate` | any signed-in user · text only | `{translations: {lang: {title, description}}}` for every `target_languages` |
| `POST /ai/moderate` | seller | `{safe, labels[], reasons[]}` |

## Admin (`/api/v1/admin/*`, admins only, for oneova.web.app/admin)

| Endpoint | Returns |
|---|---|
| `GET /admin/jobs?status=&kind=&seller_id=&limit=&before=` | Newest-first jobs with stage, cost, attempts, error, `waiting_callback`; page with `next_before` |
| `GET /admin/system-health` | `status` (ok/degraded), provider breakers, latency and success rate, queue depth, running jobs, daily spend vs budget, backends |

## Webhooks (`/api/v1/webhooks/*`)

| Endpoint | Caller and auth | Behaviour |
|---|---|---|
| `POST /webhooks/ai` | Self-hosted model servers in async mode. Headers `X-Oneova-Timestamp` and `X-Oneova-Signature: sha256=HMAC(secret, "<ts>.<raw body>")`; at most 5 min old (`OVA3D_AI_WEBHOOK_SECRET`) | Body `{job_id, stage, capability, task_id, status, outputs{name: relative path}, gpu_seconds, metrics, error}`. Stores the result on the parked stage and re-queues it. Duplicates and stale tasks return `204 X-Outcome: ignored`. Returns `404` when no secret is configured |
| `POST /webhooks/storage` | GCS → Pub/Sub notification push (OIDC) for `OBJECT_FINALIZE` under `shops/{uid}/products/{pid}/` | Sniffs and virus-scans each upload as it lands. Bad files are deleted and audited. A clean result is remembered per object generation, so the pipeline skips re-scanning |

When a provider has `callback_url` set (e.g. TRELLIS), the model server answers `202 {task_id}`.
The stage is parked without holding a worker, and the callback resumes it. Cloud Scheduler calls
`POST /internal/v1/sweep` every 5 minutes to re-submit tasks that never called back
(`OVA3D_CALLBACK_TIMEOUT_S`, default 30 min).

## Internal (not public)

| Path | Caller | Notes |
|---|---|---|
| `POST /internal/v1/tasks/{light\|heavy}` | Pub/Sub push (OIDC token, audience `https://ova3d-worker`, service account `ova3d-pubsub-push`) | `204` = ack, `503` = retry with backoff |
| `GET /internal/v1/providers` | Admin dashboard | Router health, breaker state, latency, success rate, daily spend |
| `POST /internal/v1/providers/{id}/{enable\|disable}` | Admin | Per instance. For a fleet-wide change, edit `providers.yaml` and redeploy |
| `GET /healthz`, `GET /readyz`, `GET /metrics` | Cloud Run, Managed Prometheus | `/metrics` needs `OVA3D_METRICS_TOKEN` in staging and production |

The OpenAPI schema is served at `/openapi.json` and `/docs` outside production.
