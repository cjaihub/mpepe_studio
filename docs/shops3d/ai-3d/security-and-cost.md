# Security architecture and cost optimization

## Security

| Control | Implementation |
|---|---|
| Authentication | The app's Firebase session is checked by the callables (`requireAccount`, App Check per global options). The API accepts only the functions service account (Cloud Run IAM + `GatewayVerifier` on the OIDC token) and takes the caller from its headers. Direct Firebase ID tokens remain supported for local/staging use (`FirebaseTokenVerifier`, `check_revoked=True`). Workers accept only Pub/Sub OIDC tokens with the expected audience and service account (`PubSubPushVerifier`). |
| Role-based access | `application/access.py`. Anyone signed in can run a shop, so access is by ownership: only the product's `ownerId` (or an admin) can generate, edit or publish its model. Only admins can override the quality gate or toggle providers. Other sellers' jobs return 404. |
| Input validation | Strict pydantic schemas (`extra="forbid"`, regex ids, numeric ranges). Upload paths must sit inside the seller's own folder (normalized, no traversal). Types are sniffed from magic bytes, never trusted from headers. Pillow has a decompression-bomb guard. GLBs are parsed with bounds checks. |
| Upload validation | Client side: storage.rules limit uploads to the product owner, image/video types and size. Server side: count, size, type sniffing, minimum resolution, video duration of 90 s or less. |
| Virus scanning | ClamAV sidecar (clamd INSTREAM) on every photo, video and texture. Fails closed: if the scanner is down, the stage retries and never skips. Infected files are deleted and audited. |
| Content moderation | Router `content_moderation` on every job before any GPU spend. |
| Signed URLs | Cloud CDN signed URLs for published assets. GCS V4 signed URLs (via IAM signBlob, no key files) for drafts. |
| Rate limiting | Per-user windows: generate 20/h, write 120/min (Firestore-backed, fleet-wide), read 600/min (per instance), plus Cloud Armor on the HTTPS load balancer. |
| Audit logging | Every create, edit, publish, revert, delete, provider toggle, malware hit, moderation block and duplicate-listing flag goes to `three_d_audit` and to structured Cloud Logging. Raw IPs are never stored (`hash_ip`). |
| Encryption | Google-managed encryption at rest by default. CMEK on the bucket and Firestore is optional. TLS everywhere. Secrets live in Secret Manager and are mounted as env vars. |
| Least privilege | Separate service accounts for the API, workers and Pub/Sub push, each with only the roles it needs (`infra/three_d.tf`). Ingress is internal-only for workers and LB-only for the API. |
| Secure by default | `Settings` refuses to start staging or production with in-memory backends, static tokens, no scanner, no push audience, or the fake provider. API docs are off in production. Security headers are set and responses default to `no-store`. |
| Concurrency safety | Revision-checked saves (Firestore transactions) plus `If-Match`. Leases stop two workers from running the same stage. |

## Smart Cost Engine

Before any AI runs (`application/cost_engine.py`):

1. **Running job** for the product → join it (no new spend).
2. **Valid model exists** for the same media fingerprint and product media revision → reuse it.
3. **Exact duplicate media** from the same seller on another product → clone the version (zero AI).
   A duplicate from a different seller is flagged for trust and safety, not reused.
4. **Estimate** = sum of the router's estimates for each capability in the job plan, from the provider it would pick now.
5. **Per-job ceiling** from the seller's entitlement (`maxCostPerJobUsd`).
6. **Platform daily budget** kill switch (`OVA3D_DAILY_BUDGET_USD`) → 503 with retry later.
7. **Monthly quota** consumed atomically. It is refunded on failure or cancel.

During the pipeline:
- Moderation and analysis run before generation, so rejected media never reaches the GPU.
- Generation uses only the usable views (8 at most), chosen by analysis.
- Optional stages (repair, texture, render, AI review) are skipped when no provider is configured.
- Every provider call records the real cost in the job and in `three_d_spend`. The
  `ova3d_job_cost_usd` and `ova3d_provider_cost_usd_total` metrics feed the dashboard and the 80% budget alert.
- Edits are data. Saving, previewing and publishing never call AI. Material edits are baked
  with a pure-Python GLB patch.
- GPU tiers: TRELLIS on Vertex for quality, TripoSR on Cloud Run GPU (scales to zero) as the
  cheap, fast fallback. The router's `cheapest` and `fastest` strategies pick tiers per stage.

Indicative unit cost (to validate in staging): analysis plus moderation ≈ $0.004, TRELLIS
≈ 90 GPU-s on L4 ≈ $0.06, toolchain ≈ $0.001. That is about **$0.07 per new model**, and
**$0** for reused or cloned ones.
