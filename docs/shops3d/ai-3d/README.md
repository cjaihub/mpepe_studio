# AI 3D for 3D Shops

Sellers turn the photos already on a product into an optimized, quality-checked 3D model,
adjust it, and publish it. Publishing sets the product's `model3dUrl` / `model3dIosUrl`, so the
existing 3D Shops feed, product screen and AR show it with no other change. Generation runs on
Oneova's own GPUs (open-source models). Listing help (title, description, category, tags,
translation, policy check) uses Vertex AI / OpenRouter.

## How it fits into what already exists

| Existing piece | How AI 3D uses it |
|---|---|
| `products/{id}` (3D Shops catalog) | Reads `ownerId`, `name`, `category`, `imageUrl(s)`. On publish writes only `model3dUrl`, `model3dIosUrl`, `model3dVersionId`, `model3dSource`, `updatedAt` (merge). Never touches price, stock, variants or checkout. |
| `shops/{uid}/products/{pid}/*` (Storage) | The photos the seller already uploaded are the input. No new upload path or storage rule. |
| `ProductEditorScreen` | Its 3D section now offers **Make 3D model from photos** next to **Upload .glb**, shows background progress, and links to the studio. A seller's own GLB is never replaced unless they publish an AI model. |
| `Product3DViewer`, feed, AR | Unchanged; they read `model3dUrl` as before. |
| Callables + `guard/protect.ts` | New `model3d`, `productAi`, `model3dAdmin` callables reuse `requireAccount`, `limit`, `isAdmin` and App Check (global options). |
| `notifications` + `onNotificationCreated` | The service writes a notification doc; the existing trigger applies the user's settings and sends the push. |
| `infra/` terraform | `infra/three_d.tf` adds the services, topics and IAM; it reuses the `oneova-looks-*` image repository and the `compute-jobs-dead-letter-*` topic. |

## Code

| Path | What |
|---|---|
| `packages/three_d_service` | Python service: AI Router, pipeline, Smart Cost Engine, editor/versioning, REST used by the callables and workers |
| `packages/three_d_model_server` | Self-hosted GPU server (TRELLIS / TripoSR / mesh tools) |
| `functions/src/shops3d/model3d.ts`, `model3d_logic.ts` | Callables the app uses |
| `lib/shops3d/data/model3d_repository.dart` | App client (callables + live Firestore job progress) |
| `lib/shops3d/widgets/ai_model_panel.dart` | The panel inside the product editor |
| `lib/shops3d/screens/model_studio_screen.dart` | `/shops/product/model?id=` — light, angle, material, AI actions, versions, publish |
| `infra/three_d.tf` | Cloud Run (API, workers, GPU servers), Pub/Sub, scheduler, IAM, secrets |

## Docs

| Doc | Covers |
|---|---|
| [architecture.md](architecture.md) | Pipeline, modules, sequence diagrams, design decisions, testing |
| [api.md](api.md) | Callable ops and the service routes behind them |
| [data.md](data.md) | Firestore collections, queues, storage |
| [security-and-cost.md](security-and-cost.md) | Security controls and the Smart Cost Engine |
| [deployment.md](deployment.md) | Terraform, images, functions config, rollout |
| [operations.md](operations.md) | Metrics, alerts, runbooks, disaster recovery |
| [roadmap.md](roadmap.md) | What's next |
