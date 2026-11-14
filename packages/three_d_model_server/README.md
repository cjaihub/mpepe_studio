# Oneova 3D model server (self-hosted)

Runs the GPU work for the 3D Intelligence Service on Oneova's own Google Cloud project.
No third-party 3D SaaS (Meshy-style APIs) is used.

| Image | Model | License | Serves | Where |
|---|---|---|---|---|
| `ova3d-model-trellis` | TRELLIS image-large | MIT | `image_to_3d` (multi-view) | Vertex AI endpoint, L4/A100 |
| `ova3d-model-triposr` | TripoSR | MIT | `image_to_3d` (fast fallback) | Cloud Run GPU (L4), scales to zero |
| `ova3d-meshtools` | trimesh, pyrender, Real-ESRGAN | MIT / MIT / BSD-3 | `mesh_repair`, `texture_enhancement`, `preview_render` | Cloud Run GPU |

Avoid models whose licenses cap monthly users or revenue (e.g. Hunyuan3D community
license, Stability community license) unless legal has approved them: Oneova targets
millions of users.

**Status:** the code follows the upstream projects' published inference APIs but has
**not been run on a GPU yet**. Before deploying, build each image, pin `TRELLIS_REF` /
`TRIPOSR_REF` to reviewed commits, place weights under `weights/`, and run the smoke
test in `docs/3d-intelligence/deployment.md#production-rollout-plan`.

The wire contract is defined in
`packages/three_d_service/src/oneova3d/ai_router/providers/self_hosted.py`.
