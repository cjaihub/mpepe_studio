# Operations: monitoring, runbooks, disaster recovery

## Metrics (Prometheus, `/metrics`)

| Need | Metric |
|---|---|
| AI generation time | `ova3d_job_duration_seconds{kind,status}`, `ova3d_stage_duration_seconds{stage}` |
| Success / failure rate | `ova3d_jobs_total{kind,status}` |
| GPU utilization | Cloud Monitoring `aiplatform…/accelerator/duty_cycle`; Cloud Run GPU utilization |
| Storage usage | `ova3d_storage_bytes_written_total{kind}` plus bucket `storage/total_bytes` |
| Queue depth | Pub/Sub `num_undelivered_messages` for `sub-ova3d-light-*`, `sub-ova3d-heavy-*`, and their dead-letter count |
| Average generation cost | `ova3d_job_cost_usd`, `ova3d_provider_cost_usd_total{provider}` |
| Model quality scores | `ova3d_quality_score` |
| API latency | `ova3d_http_request_seconds{route}` |
| Router health | `ova3d_provider_calls_total{outcome}`, `ova3d_provider_seconds`, `GET /internal/v1/providers` |
| Cost engine | `ova3d_cost_decisions_total{decision}` |

The dashboard is in `packages/three_d_service/deploy/monitoring/dashboard.json` and the alerts in `packages/three_d_service/deploy/monitoring/alerts.yaml`.
Per the admin-tools rule, the provider-health and spend panel belongs on
`oneova.web.app/admin`, which calls `GET /internal/v1/providers`. It is not in the public app.

## Runbooks

### Job failures
1. Dashboard → "Provider error rate". If one provider is failing, its breaker opens and traffic
   moves to the next one automatically. To force it off, set `enabled: false` in
   `providers.yaml` and redeploy (or use the per-instance admin toggle).
2. Check `three_d_jobs` where `status == failed`, grouped by `error.code`:
   - `invalid_input` or `unsafe_content` are seller-side and expected. Watch for spikes, which point to a client bug.
   - `provider_error` or `no_provider_available`: check the GPU endpoint health and quotas.
3. Quota is refunded automatically on failure.

### Queue backlog
1. Heavy backlog with GPU duty cycle above 85%: raise the Vertex endpoint max replicas or the Cloud Run GPU max instances.
2. Backlog with low GPU use: the workers are the bottleneck. Raise `maxScale` on `ova3d-worker-heavy`.
3. Emergency: lower `OVA3D_DAILY_BUDGET_USD` so new jobs are refused cleanly (503) while the backlog drains.

### Dead letters
Dead letters land in the shared `compute-jobs-dead-letter-<env>` topic (attribute `job_id`). After fixing the cause, republish
`{job_id, stage}` to the pool topic. Stages are idempotent, so this is safe.

## Disaster recovery

| Asset | Protection | RPO / RTO |
|---|---|---|
| Firestore | Point-in-time recovery (7 d) + daily scheduled backups (30 d) | RPO ≈ 0 (PITR) / RTO < 1 h |
| Generated assets | Content-addressed, never overwritten. Object versioning + soft delete (7 d) on `three_d/assets/`. Dual-region bucket for production | RPO 0 / RTO minutes |
| Seller uploads | Same bucket protection. Needed for "regenerate" | RPO 0 |
| Jobs in flight | Pub/Sub retains 3 days. Stages resume from checkpoints | Re-drive after recovery |
| Code and config | Container images in Artifact Registry. Config in git. Infra in `deploy/` | Redeploy < 30 min |
| Region outage | API and workers are stateless: deploy to a second region behind the same LB. The router's `regions` field can steer GPU calls to a healthy region | RTO < 2 h |
| GPU provider outage | Router fails over between TRELLIS (Vertex) and TripoSR (Cloud Run GPU) automatically | Reduced quality tier, no downtime |

Buyers keep working through most incidents: published models are static, CDN-cached files
and need no service beyond the manifest call.

Drills: restore a Firestore backup into a scratch project every quarter, and fail over the
API to the second region twice a year.
