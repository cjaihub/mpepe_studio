# Deployment and rollout

## Local development

```bash
cd packages/three_d_service && pip install -e ".[dev]" && pytest -q
```
```bash
OVA3D_STATIC_TOKENS='{"dev":"me:seller"}' uvicorn --factory oneova3d.main:app --reload
```
Dev mode uses in-memory stores and deterministic fake providers that still produce real GLB/PNG files.

Functions: `npm --prefix functions run build && npm --prefix functions test` (includes `lib/shops3d/__tests__`).
Flutter: `flutter test test/shops3d`.

## Images

All images go to the existing `oneova-looks-<env>` Artifact Registry repository.

| Image | Built from |
|---|---|
| `three-d-api` | `packages/three_d_service` (`docker build --target api`) — API and light worker |
| `three-d-heavy` | `packages/three_d_service` (`--target heavy`: ffmpeg, glTF-Transform, Blender for USDZ) |
| `three-d-model-triposr`, `three-d-meshtools` | `packages/three_d_model_server` (`--build-arg MODEL=triposr|meshtools`) |
| `three-d-model-trellis` | same, `MODEL=trellis`, deployed as a Vertex AI endpoint (custom container, L4/A100) |

## Infrastructure (`infra/three_d.tf`)

`terraform apply` with:
- `functions_service_account` — the account the Cloud Functions run as. It is the only identity
  allowed to invoke `ova3d-api`, and the API trusts caller headers only from it (`OVA3D_AUTH_BACKEND=gateway`).
- `three_d_bucket` — the Firebase Storage bucket.
- `three_d_trellis_endpoint_id` — after deploying TRELLIS to Vertex (empty = TripoSR only).

It creates: service accounts and IAM, `ova3d-api` (custom audience `https://ova3d-api`),
`ova3d-worker-light` / `ova3d-worker-heavy` (internal, audience `https://ova3d-worker`), the
TripoSR and mesh-tools GPU services (L4, scale to zero), the `ova3d-light/heavy/storage-events`
topics with push subscriptions into the shared dead-letter topic, the GCS notification on
`shops/`, the 5-minute sweeper job, and the `ova3d-ai-webhook-secret` / `ova3d-metrics-token` secrets.

Then:
1. Add secret values (`ova3d-ai-webhook-secret`; `OPENROUTER_API_KEY` already exists).
2. Set `OVA3D_SERVICE_URL` (terraform output `ova3d_api_url`) in `functions/.env.<project>` and deploy the functions:
   ```bash
   firebase deploy --only functions:model3d,functions:productAi,functions:model3dAdmin
   ```
3. Deploy the rules and indexes:
   ```bash
   firebase deploy --only firestore:rules,firestore:indexes
   ```
4. Add a bucket lifecycle rule that deletes `three_d/work/` after 7 days (failed jobs keep their
   work files so a retry can resume; successful jobs clean up themselves).
5. Import `packages/three_d_service/deploy/monitoring/dashboard.json` and the alert policies.

Until `OVA3D_SERVICE_URL` is set, the callables answer "3D models are not available yet" and the
editor keeps working exactly as before.

## Production rollout plan

| Phase | Audience | Exit criteria |
|---|---|---|
| 0. GPU smoke test | Staging | 10 golden products produce valid GLBs; median quality ≥ 0.7; p95 under 4 min |
| 1. Internal | Staff shops (entitlement 50/month in `three_d_entitlements`) | 100 models, ≥ 90% success, no P1 alerts for 7 days |
| 2. Beta | Remote Config flag gating the editor's AI button for 5% of sellers | Cost per model ≤ $0.10; ≥ 60% of generated models published |
| 3. GA | All sellers | Queue alerts quiet at peak; GPU duty cycle < 85% |

Rollback: redeploy the previous image tag. Published models are immutable files referenced by
`model3dUrl`, so a code rollback never breaks a live product.
