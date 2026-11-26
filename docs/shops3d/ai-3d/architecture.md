# AI 3D for 3D Shops — Architecture

> **Entry point:** the app never calls the service directly. It calls the `model3d` /
> `productAi` callables (functions/src/shops3d), which run `requireAccount`, `limit` and
> `isAdmin`, then forward to `ova3d-api` with an ID token for the functions service account
> and the caller in `X-Oneova-Uid` / `X-Oneova-Roles`. Where the diagrams below show the app
> talking to the API, read "through the callables".

An independent service that turns 5–20 seller photos (or one short video) into an optimized,
quality-checked, web- and AR-ready 3D product model, and lets sellers edit, version and
publish it. It plugs into the existing platform through APIs and never touches Payments,
Live Streaming, Messaging, Reels or Authentication.

**Hard rules**
- 3D generation runs only on **self-hosted open-source models** in Oneova's own Google Cloud
  project (no third-party 3D SaaS such as Meshy).
- Language and vision tasks use **Vertex AI** and **OpenRouter** only, which Oneova already uses.
- Every AI call goes through the **AI Router**. No code depends on one provider.

## 1. System context

```mermaid
flowchart LR
  subgraph Clients
    A[Oneova app<br/>Flutter]:::c
    W[oneova.web.app/admin]:::c
  end
  subgraph Existing Oneova modules
    AUTH[Firebase Auth]:::e
    MKT["Marketplace<br/>products/{id}"]:::e
    NOTIF["Notifications<br/>notifications + FCM"]:::e
    ST[(Firebase Storage)]:::e
  end
  subgraph 3D Intelligence Service
    API[ova3d-api<br/>Cloud Run]:::s
    LQ[[Pub/Sub ova3d-light]]:::q
    HQ[[Pub/Sub ova3d-heavy]]:::q
    WL[worker-light<br/>Cloud Run]:::s
    WH["worker-heavy<br/>Cloud Run + ffmpeg, glTF-Transform, Blender"]:::s
    FS[("Firestore three_d_*")]:::d
    CDN[Cloud CDN<br/>signed URLs]:::s
  end
  subgraph Self-hosted GPU
    TR[TRELLIS<br/>Vertex AI endpoint]:::g
    TS[TripoSR<br/>Cloud Run GPU]:::g
    MT["mesh tools<br/>repair, texture, render"]:::g
  end
  subgraph LLM providers
    VX[Vertex AI Gemini]:::g
    OR[OpenRouter]:::g
  end
  A -- ID token --> API
  A -- uploads --> ST
  A -. live job progress .-> FS
  A -- GLB/USDZ --> CDN
  API --> FS & LQ
  API -. reads .-> MKT
  LQ --> WL
  HQ --> WH
  WL & WH --> FS & ST
  WL & WH -- AI Router --> TR & TS & MT & VX & OR
  WL --> NOTIF
  CDN --> ST
  AUTH -. verifies .- API
  classDef c fill:#eef,stroke:#88a
  classDef e fill:#f4f4f4,stroke:#999
  classDef s fill:#fee,stroke:#c66
  classDef q fill:#ffe,stroke:#cc6
  classDef d fill:#efe,stroke:#6a6
  classDef g fill:#eef7ff,stroke:#69c
```

## 2. Internal modules (Clean Architecture)

| Layer | Module | Path | Responsibility |
|---|---|---|---|
| Domain | Entities | `domain/models.py` | `Model3D` aggregate, `ModelVersion`, `GenerationJob`, `EditState`, `QualityReport` |
| Domain | GLB toolkit | `domain/glb.py` | Pure-Python GLB parse/write, stats, material and texture edits |
| Ports | Interfaces | `ports.py` | Repositories, BlobStorage, CdnSigner, JobQueue, Notifier, ProductCatalog, EntitlementPolicy, TokenVerifier, MalwareScanner, RateLimiter, FrameExtractor |
| Application | Generation | `application/generation.py` | Start, join, clone, cancel jobs; validate media |
| Application | Smart Cost Engine | `application/cost_engine.py` | Reuse, dedupe, estimate, budget, quota |
| Application | Pipeline + runner | `application/pipeline.py` | Idempotent stages, retries, leases, notifications |
| Application | Asset pipeline | `application/assets.py` | Content-addressed storage, edit baking, delivery manifests |
| Application | Quality | `application/quality.py` | Structural checks combined with AI visual review |
| Application | Editor | `application/editor.py` | Versions, edits, preview, publish, revert, delete, GC |
| AI Router | Router | `ai_router/` | Provider registry, scoring, circuit breakers, fallback |
| Infrastructure | Adapters | `infrastructure/` | Firestore, GCS, Pub/Sub, Firebase Auth/FCM, ClamAV, Cloud CDN, ffmpeg |
| Interface | HTTP | `api/` | FastAPI routes, auth, rate limits, If-Match, idempotency |
| Composition | DI root | `container.py` | Builds every adapter from `Settings` (12-factor env) |

Map from your requested modules to the code: AI Router → `ai_router`. Vision Analysis → stage
`analyze`. Image-to-3D Engine → stage `generate` plus the `self_hosted_3d` adapter. Mesh
Optimizer → stage `optimize` plus `gltf_transform_cli`. Texture Generator → stage `texture`.
Quality Verification → stage `validate` plus `quality.py`. Asset Pipeline and Storage Manager
→ `assets.py` plus the GCS adapter. CDN Delivery → `CloudCdnSigner` plus `manifest()`.
Background Worker Manager → `JobRunner` plus Pub/Sub pools. Monitoring → `observability/`.
Cost Analytics → `cost_engine.py`, the `ova3d_*cost*` metrics and `three_d_spend`.

### Independent scaling

| Component | Runs on | Scales on |
|---|---|---|
| API | Cloud Run `ova3d-api`, min 1, max 200, concurrency 80 | requests |
| Light stages (ingest, analyze, validate, finalize) | `ova3d-worker-light`, concurrency 8 | `ova3d-light` backlog |
| Heavy stages (generate, repair, texture, optimize, export) | `ova3d-worker-heavy`, 4 vCPU / 8 GiB | `ova3d-heavy` backlog |
| TRELLIS | Vertex AI endpoint (L4/A100) | GPU duty cycle (autoscaling) |
| TripoSR, mesh tools | Cloud Run GPU, scale to zero | requests |

## 3. Seller workflow — sequence

```mermaid
sequenceDiagram
  autonumber
  actor S as Seller app
  participant ST as Firebase Storage
  participant API as ova3d-api
  participant CE as Smart Cost Engine
  participant FS as Firestore
  participant Q as Pub/Sub
  participant W as Workers
  participant R as AI Router
  participant N as Notifications
  S->>ST: upload 5–20 photos / 1 video to shops/{uid}/products/{pid}/{uid}/{productId}/…
  S->>API: POST /api/v1/3d/jobs (Idempotency-Key)
  API->>API: verify Firebase token · seller owns product · paths · sizes · types
  API->>CE: evaluate(product, media fingerprint)
  alt same media already modelled
    CE-->>API: reuse_existing / clone_from (no AI cost)
    API-->>S: 200 {version_id}
  else job already running
    CE-->>API: join_active_job
    API-->>S: 202 {job}
  else proceed (quota consumed)
    API->>FS: create job + set model.active_job_id
    API->>Q: publish(light, ingest)
    API-->>S: 202 {job}
    Note over S: Sheet closes; status card listens to three_d_jobs/{id}
  end
  loop each stage (idempotent, leased, retried)
    Q->>W: push (OIDC)
    W->>FS: lease stage
    W->>R: capability call(s)
    R-->>W: result (fallback across providers)
    W->>FS: checkpoint artifacts, progress %
    W->>Q: publish(next pool, next stage)
  end
  W->>FS: finalize → new draft version · model.draft_version_id
  W->>N: "Your 3D model is ready"
  S->>API: GET /models/{id}/editor → preview → POST /publish (If-Match)
```

Pipeline stages: **ingest** (sniff types, virus-scan, image checks, video→frames, perceptual
dedupe) → **analyze** (moderation + view selection) → **generate** (image→3D) → **repair** →
**texture** → **optimize** (LOD 1.0/0.5/0.2/0.05, meshopt, WebP textures) → **validate**
(structural checks + renders + AI review) → **export** (USDZ, thumbnail) → **finalize**
(content-addressed assets, version, notification).

## 4. Buyer workflow — sequence

```mermaid
sequenceDiagram
  actor B as Buyer app
  participant API as ova3d-api
  participant CDN as Cloud CDN
  B->>API: GET /api/v1/3d/models/{productId}
  alt no published model
    API-->>B: 404, so the "View in 3D" button stays hidden
  else
    API-->>B: manifest {lods[], usdz, poster, lighting, camera} with signed CDN URLs
    B->>CDN: GET poster, then GET LOD (lighter LOD first on heavy files)
    Note over B: rotate · zoom · pan · fullscreen · AR (Scene Viewer / Quick Look)
  end
```

The default product page (images, description, price, reviews) is unchanged.
In 3D Shops the buyer side needs nothing new: publishing writes `products/{id}.model3dUrl`
and the existing `Product3DViewer`, feed and AR read it.

## 5. Editor — service interaction

```mermaid
flowchart TB
  E[Editor screen] -->|"GET editor · ETag = rev"| API
  E -->|"PATCH materials, lighting, camera · If-Match"| API
  E -->|"POST textures · If-Match"| API
  API --> ES[EditorService]
  ES -->|"new immutable version, parent = previous draft"| V[(versions)]
  ES -->|"preview / publish: bake edits into each LOD"| AS[assets.render]
  AS --> GCS[(content-addressed assets)]
  ES -->|"improve · regenerate · compress · export"| GS[GenerationService.follow_up]
  GS --> Q[[Pub/Sub]]
```

- Geometry is never copied between versions. Versions point to shared, content-addressed blobs.
- Material and texture edits live in `edit_state` and are **baked** into the GLBs on preview or
  publish. Lighting and camera are viewer settings and are never baked.
- Publishing is gated by `quality.passed`. Only an admin can override the gate.
- Deleting a version garbage-collects blobs that no other version uses.

## 6. Folder structure

```
packages/three_d_service/
├── pyproject.toml · Dockerfile (targets: api, heavy) · bin/ova3d-usdz
├── config/providers.yaml (prod) · providers.dev.yaml (fakes)
├── infra/three_d.tf · cloudrun/{api,workers}.yaml · monitoring/{dashboard.json,alerts.yaml}
├── src/oneova3d/
│   ├── domain/        models.py · glb.py · errors.py
│   ├── ports.py
│   ├── ai_router/     base.py · router.py · health.py · providers/{llm,self_hosted,toolchain,fake}.py
│   ├── application/   generation.py · cost_engine.py · pipeline.py · editor.py · assets.py · quality.py · access.py
│   ├── infrastructure/ memory.py · firestore.py · gcp.py · security.py · media.py
│   ├── api/           routes.py · dependencies.py · schemas.py
│   ├── observability/ metrics.py · logging.py
│   ├── config.py · container.py · main.py
└── tests/             router, domain, end-to-end generation, editor API
packages/three_d_model_server/   self-hosted GPU server (TRELLIS / TripoSR / mesh tools)
functions/src/shops3d/           model3d / productAi / model3dAdmin callables (app entry point)
lib/shops3d/data/model3d_repository.dart, widgets/ai_model_panel.dart, screens/model_studio_screen.dart
infra/three_d.tf                 Cloud Run, Pub/Sub, scheduler, IAM
```

## 7. Key design decisions

| Decision | Why |
|---|---|
| One stage per queue message, checkpointed in the job doc | Retries rerun one stage, never the whole GPU job; any worker can resume |
| Two pools (light/heavy) on separate topics and services | IO-bound work never queues behind GPU/CPU work |
| Content-addressed, immutable asset keys | Free dedupe, `Cache-Control: immutable`, no CDN invalidation, safe rollback |
| Edits stored as data, baked lazily | Saves are instant and cheap; GPU work only happens on explicit AI actions |
| Optimistic concurrency (revision + `If-Match`) | Two devices editing at once cannot overwrite each other |
| Firestore listeners for progress | No polling and no loading screens; it reuses the app's existing realtime stack |
| Pure-Python GLB toolkit | Validation and material edits need no native toolchain in the API image |
| Providers declared in YAML, adapters registered | Add, remove or re-weight providers without code changes; plug-ins by dotted path |

## 8. Testing strategy

| Level | What | Where |
|---|---|---|
| Unit | Router scoring, filters, breaker, fallback; GLB parse/edit; quality scoring; CDN signature; config hardening | `tests/test_ai_router.py`, `tests/test_domain.py` |
| Integration (in-process) | Full pipeline with deterministic fake providers that produce real GLB/PNG artifacts; Pub/Sub push endpoint; RBAC; rate limits; malware; moderation; retries; quota refunds | `tests/test_generation_flow.py` |
| API contract | All 15 editor endpoints: concurrency, materials/texture baking, publish gate, revert, delete rules, improve/compress/regenerate/export | `tests/test_editor_api.py` |
| Flutter | Model parsing, LOD choice, client headers and error mapping | `test/three_d/` |
| Staging (to add) | Firestore + Storage emulators for the `firestore.py`/`gcp.py` adapters; GPU smoke test per model image; load test (k6) at 2× expected peak | see `deployment.md` |
