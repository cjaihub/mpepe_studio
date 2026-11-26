# Live scan, condition and 3D library — shared contract

Status: agreed 2026-11-21. Every live-scan workstream builds against this file. Change it
only in a commit of its own, and tell the other workstreams.

Plan and reasons: the "Self-Hosted Models on Google Cloud" doc
(https://claude.ai/artifact/XwXC2eV2Ro1AuunZnV98iu), sections *Live scan* and *Training pipeline*.

## Goal

A seller films any item for about one minute with the live camera — a used phone, a new
car's outside and inside, a sofa — and gets an exact, photo-real 3D model with its real
details. Buyers rotate, zoom, inspect pinned details and place it in their room (AR), each on
their own phone at the same time. Every scan goes into a shared library, so the next seller
of the same new item can reuse it instead of paying for another reconstruction.

**Reconstruction, not generation.** The model is rebuilt from the real frames (camera path →
Gaussian splat → mesh → texture from real pixels). Generative models (TRELLIS.2, TripoSR) only
fill surfaces the camera never saw, and those are reported as `notFilmedRatio`.

## Licenses (all allow paid use)

| Step | Tool | License |
|---|---|---|
| Background cut-out | BiRefNet | MIT |
| Camera path | COLMAP, GLOMAP; MapAnything **Apache variant** (`facebook/map-anything-apache`) | BSD-3; Apache-2.0 |
| Feature matching (optional) | LightGlue with ALIKED or DISK — **not SuperPoint** | Apache-2.0 |
| Splat (+ 2DGS mode) | gsplat | Apache-2.0 |
| Mesh | Open3D (TSDF fusion) | MIT |
| Gap fill | TRELLIS.2 / TRELLIS via `oneova_raster` (no nvdiffrast), TripoSR | MIT |
| App splat viewer | GaussianSplats3D (or a Flutter-side renderer) | MIT |

Never: graphdeco-inria/gaussian-splatting, hbb1/2d-gaussian-splatting (research only),
MASt3R/DUSt3R (CC-BY-NC-SA), VGGT (research license), SuperPoint weights, InstantMesh's
Zero123++ weights (CC-BY-NC), **nvdiffrast / nvdiffrec** (NVIDIA research-only — TRELLIS and
TRELLIS.2 must use `oneova_raster` instead).

## 1. Firestore

### `products/{id}` (existing shared catalog doc) — new fields

Seller-writable (validated in `firestore.rules` → `validShopProduct`):

```jsonc
"condition": {                      // optional on EVERY product; new goods may omit it
  "grade": "new" | "like_new" | "good" | "fair" | "for_parts",
  "notes": "≤ 1000 chars",
  "aiChecked": true,                // grade came from / was checked by the AI condition task
  "updatedAt": <serverTimestamp>
},
"defects": [                        // ≤ 30; buyers see confirmed ones with a photo only
  {
    "id": "d_<12 url-safe chars>",
    "kind": "scratch|dent|stain|tear|crack|missing_part|wear|other",
    "label": "Scratch on left side",          // ≤ 80
    "note": "",                                // ≤ 300
    "photoUrl": "https://…",                   // real close-up (scan frame crop or seller photo)
    "partId": "main",                          // ScanPart.id it is pinned on
    "position": "0.12 0.40 -0.03",             // model-viewer hotspot format, metres, glTF axes
    "normal": "0 0 -1",
    "source": "ai" | "seller",
    "confirmed": false                         // AI finds start false; seller confirms
  }
]
```

Server-only (rules reject seller writes: `serverProductKeys()`):

```jsonc
"modelSource": "scan" | "library" | "ai" | "upload",
"libraryAssetId": "lib_…",          // set when the product reuses a library model
"scanParts": [                      // ≤ 6, order = display order
  {
    "id": "main" | "<part id>",     // "main" always mirrors model3dUrl / model3dIosUrl
    "kind": "exterior" | "interior" | "detail",
    "label": "Outside" | "Inside" | "Engine bay" …,
    "glbUrl": "https://…",          // LOD manifest stays on three_d_models; this is the default LOD
    "usdzUrl": "https://…",
    "splatUrl": "https://…/scene.spz",
    "posterUrl": "https://…",
    "notFilmedRatio": 0.07,
    "libraryAssetId": "lib_…"
  }
]
```

`model3dUrl` / `model3dIosUrl` keep working: the service writes the `main` part's GLB/USDZ
there too, so older app builds still show a model.

### `biz_shops/{uid}.consents` (seller-writable, once during shop setup)

```jsonc
"consents": { "trainModels": bool, "shareScans": bool, "at": <serverTimestamp> }
```

Asked once in the shop setup wizard as a separate, unticked choice; switchable later in
shop settings. `trainModels` → listings and scans may feed the training pipeline.
`shareScans` → scans of **new** items may be offered to other sellers from the library.

### Server-only collections (deny-all in rules; Admin SDK)

- `three_d_scans/{scanId}`: `{seller_id, product_id, part_id, part_kind, storage_prefix,
  frame_count, duration_s, device, has_poses, status, job_id, created_at}`
- `three_d_library/{assetId}`: `{title, brand, model, category, gtin, part_kinds[],
  condition_class: "new", owner_shop_id, share_ok, quality_score, uses_count,
  embedding: Vector(768) /* SigLIP image */, text_embedding: Vector(768), source_product_id,
  source_versions: {partId: versionId}, created_at}`. Firestore vector index on `embedding`
  (COSINE) — see `firestore.indexes.json`.
- Existing `three_d_jobs`, `three_d_models` gain `part_id`. The model doc id is
  `{productId}` for part `main` and `{productId}--{partId}` for other parts.

## 2. Storage

| Path | Who | What |
|---|---|---|
| `shops/{uid}/products/{pid}/scans/{scanId}/f_{0000}.jpg` | seller writes, **seller-only read** | Keyframes (JPEG/WebP ≤ 10 MB; long edge 1920–2560 px) |
| `shops/{uid}/products/{pid}/scans/{scanId}/scan.json` | same | Capture metadata (below) |
| `ova3d-assets` bucket (service) | service | Splat, GLB LODs, USDZ, posters, defect crops (public via signed CDN URLs) |

Raw frames may show the seller's home, so they are never public.

`scan.json`:

```jsonc
{
  "version": 1, "scanId": "s_…", "productId": "…", "partId": "main", "partKind": "exterior",
  "mode": "object" | "room",          // room = interior scans (camera inside, looking out)
  "device": {"model": "…", "os": "android 15", "hasDepth": false},
  "durationS": 58.2,
  "frames": [
    {"file": "f_0000.jpg", "t": 0.12, "sharpness": 182.4, "exposure": 0.51,
     "intrinsics": [fx, fy, cx, cy] | null,          // when the camera API exposes them
     "pose": [16 floats, column-major world_from_camera] | null,   // ARCore/ARKit if available
     "coverage": {"azimuthDeg": 35.0, "elevationDeg": 12.0}}
  ],
  "coverage": {"azimuthBins": 24, "filled": 22, "elevationBands": [0.8, 0.6, 0.2]}
}
```

## 3. Jobs (`ova3d-api`, through the `model3d` callable)

New callable ops on `model3d`: `scanStart`, `scanSubmit`, `scanStatus`.

- `scanStart {productId, partKind, partLabel?}` → `{scanId, partId, uploadPrefix, maxFrames: 300,
  minFrames: 60}`. Service creates `three_d_scans/{scanId}` (`status: "uploading"`).
- `scanSubmit {scanId}` (after `scan.json` and frames are uploaded) → `202 {job}` with
  `kind: "scan"`. Progress on `three_d_jobs/{jobId}` as today.
- `REST: POST /api/v1/3d/scans`, `POST /api/v1/3d/scans/{scanId}/submit`, `GET /api/v1/3d/scans/{scanId}`.

`JobKind.SCAN` plan (one stage per queue message, checkpointed, idempotent):

`scan_ingest` (validate scan.json, frame count, sharpness, moderation) → `scan_masks`
(BiRefNet) → `scan_poses` (COLMAP/GLOMAP; MapAnything fallback) → `scan_splat` (gsplat) →
`scan_mesh` (TSDF) → `scan_texture` (projective texturing from real frames) → `scan_defects`
(vision on frames → project to surface) → `scan_fill` (gap fill, `notFilmedRatio`) →
`optimize` → `validate` → `export` → `finalize` (writes `scanParts`, defects as
`confirmed: false`, `modelSource: "scan"`, library entry).

Model-server tasks (`POST /v1/tasks`, same contract as today):

| task | inputs | params | outputs |
|---|---|---|---|
| `scan_masks` | frame URIs | `{}` | `{masks: [png…]}` |
| `scan_reconstruct` | frames prefix + masks + scan.json | `{mode, iterations, use_poses}` | `{splat: "scene.spz", splat_ply, cameras: "cameras.json", depth: [...], coverage}` |
| `scan_mesh` | splat + cameras | `{voxel_size}` | `{glb: "mesh.glb", not_filmed_ratio}` |
| `project_points` | cameras.json + mesh | `{points: [{frame, x, y}]}` (normalized px) | `{hits: [{position, normal} | null]}` |
| `image_to_3d` | existing | `{model: "trellis2" | "trellis" | "triposr"}` | existing |

Defect detection uses the AI router capability `defect_detection` (Vertex Gemini today,
self-hosted Qwen2.5-VL later): input = keyframe URIs, output JSON per frame
`[{kind, label, box: [x0, y0, x1, y1] (0–1), confidence}]`, then `project_points` maps box
centres to the mesh. A crop of the frame becomes `photoUrl`.

## 4. Condition AI task (`productAi` → `POST /ai/condition`)

Input: `{productId, image_paths[] (≤ 10, seller's own uploads or scan frames)}`.
Output: `{grade, notes, defects: [{kind, label, image_path, box, confidence}], confidence}`.
The seller app pre-fills the condition card; nothing is saved until the seller accepts.

## 5. 3D library (`library3d` callable)

- `match {productId?, imagePaths?, title?, brand?, model?, gtin?, partKind?}` →
  `{matches: [LibraryMatch…]}` (top 5, score ≥ 0.82 cosine on `embedding`, GTIN exact match
  wins). Called before a scan starts and when a listing is created.
- `use {productId, assetId}` → copies the asset's published parts into the product's
  `scanParts` (server-side), sets `modelSource: "library"`, `libraryAssetId`; **no GPU cost**.
  Allowed only when the product's condition is unset or `new`; used items must scan.
- Entry rule: `finalize` of a scan adds/updates a library entry only when the seller's
  `consents.shareScans` is true, the product condition is `new` (or unset), and
  `quality.passed`. The original seller stays the owner; others get a copy, not edit rights.
- Duplicates: the cost engine's existing cross-seller duplicate flag still applies to
  **photos**; library reuse is the sanctioned way to share a model.

## 6. Buyer viewer

- Part switcher (Outside / Inside / details) when `scanParts.length > 1`.
- Two modes per part: **Inspect** (photo-real splat, free orbit, zoom close) and **3D / AR**
  (`<model-viewer>` GLB, `ar` with Scene Viewer / Quick Look). Interior parts open in
  Inspect with first-person look-around.
- Confirmed defects render as numbered pins (`<model-viewer>` hotspots from
  `position`/`normal`); tapping opens the real photo, label and note. A "Condition" card lists
  grade, notes and every pin; tapping a list row flies the camera to the pin.
- Badges: `modelSource.label`; "x % not filmed" when `notFilmedRatio ≥ 0.05`.
- Everything renders on the buyer's phone from CDN files, so viewers never share state.

## 7. Workstreams

| # | Workstream | Owns (files) |
|---|---|---|
| A | Guided live scan screen | `lib/shops3d/scan/**` (new), route registration in `lib/shops3d/` router file only |
| B | Server scan pipeline | `packages/three_d_model_server/**` except `oneova_raster/`, `packages/three_d_service/src/oneova3d/{domain,application/pipeline.py,application/generation.py,api/routes.py,ai_router/**}`, `config/providers*.yaml`, `infra/three_d.tf`, `functions/src/shops3d/model3d*.ts` |
| C | Condition & defects (seller) + condition AI task | `lib/shops3d/screens/product_editor_screen.dart`, `lib/shops3d/condition/**` (new), `packages/three_d_service/src/oneova3d/application/ai_service.py` (+ its tests), consent step in `lib/shops3d/screens/shop_setup_wizard_screen.dart` |
| D | Buyer viewer | `lib/shops3d/widgets/product_3d_viewer.dart`, `lib/shops3d/viewer/**` (new), `lib/shops3d/screens/shop_product_screen.dart`, `lib/shops3d/widgets/product_info_card.dart` |
| E | Open replacement for nvdiffrast | `packages/three_d_model_server/oneova_raster/**` (new) + its tests |
| F | 3D library & matching | `functions/src/shops3d/library3d*.ts` (new), `packages/three_d_service/src/oneova3d/application/library.py` (new), `firestore.indexes.json`, `lib/shops3d/library/**` (new) |

Shared files already updated in the contract commit: `lib/shops3d/models/scan_models.dart`,
`lib/shops3d/models/shop_models.dart`, `firestore.rules`, `storage.rules`. Anything outside
your row: don't edit it; note what you need in your final report.
