# Merge notes — live-scan 3D work into the real app

Merging `claude/oneova-3d-quality-secondhand` (live scan, condition & defects, buyer viewer,
3D library, self-hosted 3D service + GPU model server) into a branch cut from
`feat/settings-autosave-reels-theme-nav-icons` (the real app and the live backend).

Date: 2026-11-26. Merge branch: `claude/merge-3d-main-44f22c`.

## The two 3D systems, and which path wins

| Need | Main line (live today) | 3D branch | Kept | Why |
|---|---|---|---|---|
| Seller's private model library, file upload (GLB/GLTF/OBJ/STL), optimise for phone/tablet/AR | `functions/src/models3d` (`model3dCreate`, `model3dWorker`, `model3dSweep`), `users/{uid}/models3d`, `model3d_jobs`, `ModelLibraryScreen` | — | **Main** | Deployed and in use; nothing on the 3D branch replaces it. |
| Photos → 3D (generation) | `model3dGenerate` / `model3dResume` → `MODEL3D_SERVER_URL` `/v1/tasks` (`image_to_3d`) | `model3d {op: generate}` → `ova3d-api` → same GPU model server; `AiModelPanel` + `ModelStudioScreen` in the editor | **Main** | Same GPU server and the same `image_to_3d` task underneath, so one path is enough. Main's flow is live, already in the product creator and library, and keeps working with the app closed. The 3D branch's `AiModelPanel` and `ModelStudioScreen` are **not merged into the app** (they would put a second "make 3D from photos" button in the editor). The `model3d` callable keeps those ops so the service stays testable; nothing in the app calls them. |
| Putting a model on a product | `model3dAttach` (copies to `shops/{uid}/products/{pid}/model/`, writes `model3dUrl/HdUrl/ArUrl`) | service `finalize` writes `scanParts` and mirrors part `main` into `model3dUrl/model3dIosUrl` | **Both, different sources** | Attach = library/upload/generated models; finalize = scans and library reuse. To keep them from contradicting each other, `model3dAttach` now also sets `modelSource` (`ai`/`upload`), drops the stale `main` entry from `scanParts` and un-pins defects on `main`; the viewer only trusts `scanParts[main]` while its `glbUrl` still equals `model3dUrl`. |
| Listing help (title, description, category, tags) | `shopListingDraft` (Vertex) | `productAi {task: description/category/tags…}` → service | **Main** | Live and already in the product creator. `productAi` is kept for the new `condition` task only (used by the condition card) and moderation. |
| Live scan (film the item, multi-part) | — | `lib/shops3d/scan/**`, `model3d {op: scanStart/scanSubmit/scanStatus}` | **3D branch** (new) | No equivalent on main. |
| Condition & defects (seller) | — | `lib/shops3d/condition/**`, `products.condition/defects` | **3D branch** (new) | New. Added to the main product editor under the 3D model section. |
| Buyer viewer: parts, Inspect (splat), pins, Condition card | single `Product3DViewer` (HD/AR files, textures, camera follow, animations) | `lib/shops3d/viewer/**` + extra hooks in `Product3DViewer` | **Main viewer + 3D branch hooks** | Main's viewer is far richer (HD file on tablets, AR file, textures, camera follow, live-stage pose sync). The 3D branch's `part` / `pins` / `onPin` / `onWebViewCreated` / `onLoaded` / `onFailed` hooks are ported into main's viewer; the `main` part keeps main's HD/AR logic. `ProductPartsViewer` wraps it on the product page. |
| 3D library (reuse scans of new items) | — | `library3d` callable, `three_d_library`, `lib/shops3d/library/**` | **3D branch** (new) | New. |
| Seller sharing choices (`consents`) | — | `biz_shops.consents`, setup-wizard step, `ShopConsentsCard` | **3D branch** (new) | Added as a step in main's setup wizard. |
| 3D service repository (Dart) | `lib/shops3d/data/model3d_repository.dart` = `Model3DRepository` (library) | same file name = `Model3dRepository` (service) | **Both, renamed** | Same file and provider name, different systems. Main's file is unchanged. The 3D branch's one becomes `lib/shops3d/data/three_d_service_repository.dart` (`ThreeDServiceRepository`, `threeDServiceRepositoryProvider`, `threeDJobProvider`, `threeDModelRecordProvider`); scan / condition code points there. |

## Callables, collections and paths — nothing live changes name

- Main's callables stay exactly as they are: `model3dCreate, model3dGenerate, model3dResume, model3dAttach, model3dDelete, model3dLinkProvider, model3dUnlinkProvider, model3dEngineStatus, model3dWorker, model3dSweep, shopListingDraft`, all commerce callables (`orderEscrow`, …).
- New callables (no name clashes): `model3d`, `productAi`, `model3dAdmin` (`functions/src/shops3d/model3d.ts`), `library3d` (`functions/src/shops3d/library3d.ts`). Without `OVA3D_SERVICE_URL` they answer "3D models are not available yet" instead of failing.
- Firestore: main's `users/{uid}/models3d`, `model3d_jobs` untouched. New: `three_d_jobs`, `three_d_models` (+`versions`) seller-read; `three_d_scans`, `three_d_library`, `three_d_malware_scans` … server-only (deny-all). `products` gains seller-written `condition`, `defects` and server-only `scanParts`, `modelSource`, `libraryAssetId`; `biz_shops` gains `consents`.
- Storage: main's `users/{uid}/models3d/**`, `shops/{uid}/products/{pid}/model/**` (server-only write), `shops/{uid}/brand`, `shops/{uid}/textures`, `shops/{uid}/products/{pid}/{file}` untouched. New: `shops/{uid}/products/{pid}/scans/{scanId}/{file}` — **seller-only read** (raw frames can show the seller's home).

## File by file

| File | Decision |
|---|---|
| `firestore.rules` | Main's rules kept as written. `validShopProduct` gains the `condition`/`defects` checks; product create/update additionally refuse seller writes to `scanParts`, `modelSource`, `libraryAssetId` (next to main's `rating`, `reviewCount`); `validShop` gains `consents` (next to main's `liveDeal`, `stageTexture`); new `three_d_jobs` / `three_d_models` read rules. |
| `storage.rules` | Main's rules kept; the private `scans/{scanId}/{file}` match is added before the public `products/{pid}/{file}` match. |
| `firestore.indexes.json` | Union: every main index plus the 3D service's indexes (`three_d_*`, library vector index). |
| `functions/src/index.ts` | Union: main's exports + `model3d, productAi, model3dAdmin` + `library3d`. The 3D branch's `./commerce/stripeEscrow` export line is dropped (main replaced Stripe escrow with `orderEscrow`). |
| `functions/src/commerce/stripeEscrow.ts`, `lib/backend/finance/stripe_commerce_service.dart` (+ compiled `functions/lib/commerce/stripeEscrow.*`) | **Stay deleted** (main removed them). The 3D branch's only change there was variant checks, which main already has in `orderEscrow.ts` + `variant_logic.ts`. |
| `lib/feed/biz_feed_screen.dart` | **Main's file kept** (the 3D branch deleted it; main still routes `/biz_feed` to it — a locked route). |
| `lib/social_hub/biz_commerce/checkout_screen.dart` | Main's version (already takes `variantId`). |
| `functions/package.json` | Main's versions (already has `googleapis`, which the 3D callables use); the test script also runs `lib/shops3d/__tests__`. |
| `functions/lib/**` | Compiled output: rebuilt with `npm run build` after the merge, not hand-merged. |
| `pubspec.yaml` / `pubspec.lock` | Main's versions; add only `google_mlkit_object_detection` and `google_mlkit_subject_segmentation` (scan screen). Lock regenerated with `flutter pub get`. |
| `lib/shared/router.dart` | Main's router; add `liveScanRoute(redirect: _requireAuth)` only. No `/shops/product/model` (Model studio not merged). |
| `lib/shops3d/models/shop_models.dart` | Main's file + `consents` on `Shop3D` and `condition`, `defects`, `scanParts`, `modelSource`, `publicDefects`, `has3d` on `ShopProduct`. |
| `lib/shops3d/widgets/product_3d_viewer.dart` | Main's viewer + part/pin hooks (see table above). |
| `lib/shops3d/screens/shop_product_screen.dart` | Main's screen; the 3D view becomes `ProductPartsViewer` and the Condition card is shown above the info card. |
| `lib/shops3d/widgets/product_info_card.dart` | Main's card + "Used · grade" pill. |
| `lib/shops3d/screens/product_editor_screen.dart` | Main's editor + "Scan in 3D" button in the 3D model block (saved products only) + Condition section; condition saved after the product. No `AiModelPanel`. The editor now follows the product live: a scan or library model that lands while it is open is adopted (unless the seller already changed the model there), so saving never puts the old model back. Choosing "Use this model" from the 3D library runs `library3d.use`. |
| `lib/shops3d/screens/shop_setup_wizard_screen.dart` | Main's wizard + a "Sharing" step before "Open". |
| `lib/shops3d/data/model3d_repository.dart` | Main's file unchanged; the 3D branch's service repository moved to `three_d_service_repository.dart` (see above). `lib/shops3d/widgets/ai_model_panel.dart` and `screens/model_studio_screen.dart` dropped. |
| `lib/shops3d/data/shop3d_repository.dart`, `screens/shop_store_screen.dart`, `screens/shops_feed_screen.dart`, `widgets/shop_stage_view.dart`, `widgets/stage_style.dart` | **Main's file** — the live-scan work did not change them; the 3D branch only had the older copy. |
| `docs/shops3d/README.md` | Main's README + a short "Live scan" section pointing at `live-scan/contract.md` and this file. |
| `android/app/src/main/AndroidManifest.xml` | Main already had the 3D branch's two lines (Scene Viewer / ARCore package queries); no change. |
| `lib/shops3d/scan/scan_entry.dart` | The scan screen's library lookup now asks the 3D library by default (on the 3D branch it was a stub that never matched). |
| `packages/three_d_service`, `packages/three_d_model_server`, `infra/three_d.tf`, `functions/src/shops3d/**`, `lib/shops3d/{scan,condition,viewer,library}/**`, `lib/shops3d/models/{scan,model3d}_models.dart`, tests | New files, taken as they are (only import fixes for the renamed repository). |

## Known gaps (not fixed in this merge)

- When a seller removes or replaces the model in the editor, the other scanned parts (inside, close-ups) stay on the listing until the seller deletes them through the service.
- A seller who has the editor open while the scan pipeline writes defects overwrites them on save (the seller's list wins).
- Model studio (lighting/material edits, versions) for scanned parts is not in the app yet; scans publish automatically.
