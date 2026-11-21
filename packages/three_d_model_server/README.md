# Oneova 3D model server (self-hosted)

Runs the GPU work for the 3D Intelligence Service on Oneova's own Google Cloud project.
No third-party 3D SaaS (Meshy-style APIs) is used.

| Image (Dockerfile target) | Serves | Where |
|---|---|---|
| `ova3d-model-triposr` (`classic`, `MODEL=triposr`) | `image_to_3d` (fast single-view) | Cloud Run GPU (L4), scales to zero |
| `ova3d-meshtools` (`classic`, `MODEL=meshtools`) | `mesh_repair`, `texture_enhancement`, `preview_render` | Cloud Run GPU (L4) |
| `ova3d-scan` (`scan`) | `scan_masks`, `scan_reconstruct`, `scan_mesh`, `project_points`; `image_to_3d model=trellis2` when built with `WITH_TRELLIS2=1` | Cloud Run GPU (L4) scale to zero; Flex-start A100 for long scans (`infra/three_d.tf`) |

## Licences

Every model and library we ship allows paid, commercial use.

| Step | Tool | Licence |
|---|---|---|
| Background cut-out | BiRefNet (`ZhengPeng7/BiRefNet`) | MIT |
| Camera path | COLMAP incl. the global mapper (GLOMAP, now part of COLMAP) | BSD-3 |
| Camera path fallback | MapAnything code + **`facebook/map-anything-apache`** checkpoint | Apache-2.0 (the default `facebook/map-anything` checkpoint is CC-BY-NC: never loaded) |
| Splat training (+2DGS mode available) | gsplat 1.5.3 | Apache-2.0 |
| Splat file | spz (nianticlabs) | MIT |
| Mesh | Open3D TSDF fusion + ray casting | MIT |
| UV unwrap | xatlas | MIT |
| UV rasterizer | `oneova_raster` (workstream E, provides the `nvdiffrast.torch` API) | MIT |
| Gap fill (optional) | TRELLIS.2 (`microsoft/TRELLIS.2-4B`) | MIT (CuMesh / FlexGEMM licences still to confirm) |
| Single-view fallback | TripoSR | MIT |
| Mesh tools | trimesh, pyrender, Real-ESRGAN | MIT / MIT / BSD-3 |

**Never** ship: graphdeco-inria/gaussian-splatting, diff-gaussian-rasterization / mip-splatting
(Inria, non-commercial), hbb1/2d-gaussian-splatting, MASt3R/DUSt3R (CC-BY-NC-SA), VGGT
(research licence), SuperPoint weights, InstantMesh's Zero123++ weights (CC-BY-NC),
**nvdiffrast / nvdiffrec** (NVIDIA research-only). TRELLIS v1 is no longer built: its GLB
export also renders through diff-gaussian-rasterization. All TRELLIS code paths are off unless
`OVA3D_TRELLIS_ENABLED=1`, and they import `oneova_raster` first.

Avoid models whose licences cap monthly users or revenue (e.g. Hunyuan3D community licence,
Stability community licence) unless legal has approved them.

## Live scan tasks (`scan/`)

Contract: `docs/shops3d/live-scan/contract.md` §3. Named inputs arrive as `params.refs`
(`manifest`, `masks`, `cameras`, `splat_ply`, `mesh`, all `gs://` in the allowed bucket); inline
answers come back in `result`.

| Task | What it does |
|---|---|
| `scan_masks` | BiRefNet cut-out per frame → `masks/f_XXXX.png` |
| `scan_reconstruct` `iterations=0` | Camera path: phone (ARCore/ARKit) poses when ≥ 80 % of frames have them; else COLMAP features + sequential matching + `global_mapper`, undistorted to PINHOLE (frames re-uploaded under `frames/`); MapAnything-apache when fewer than half the frames register. Gravity-up, item-centred, metric when the phone or MapAnything gives scale → `cameras.json` (+ `points.npy`) |
| `scan_reconstruct` `iterations>0` | gsplat training with the masks (object scans train on the item only) → `scene.ply` + `scene.spz` |
| `scan_mesh` `step=geometry` | Expected depth from the splat (`RGB+ED`) per camera → Open3D TSDF → largest component → decimate → `mesh.glb` |
| `scan_mesh` `step=texture` | xatlas UVs, `oneova_raster` UV rasterization, best real frame per face (visibility by ray cast, angle, distance), inpaint unseen texels → `textured.glb`, `not_filmed_ratio` |
| `scan_mesh` `step=fill` | Hole filling; TRELLIS.2 generative patch only where no camera looked (gated) |
| `project_points` | Defect box centres → surface position + normal (Open3D ray cast) |

`scan/geometry.py` and `scan/colmap_text.py` are pure NumPy and unit-tested on CPU:

```bash
pip install numpy pytest && pytest packages/three_d_model_server/tests
```

## Status

**Not run on a GPU yet.** The code follows the upstream projects' published APIs (READMEs and
docs read on 2026-11-21), but has not been run on a GPU. Before deploying:

1. Merge workstream E (`oneova_raster/`); the `scan` image copies it.
2. Build the `scan` target. The build checks that the pinned COLMAP has `global_mapper`. Pin
   `MAPANYTHING_REF`, `SPZ_REF` and `TRELLIS2_REF` to reviewed commits.
3. Check these items on a GPU, each against a real 60-second phone scan:
   - The `gsplat.rasterization` arguments in 1.5.3.
   - The camera convention Open3D's `integrate()` expects (we pass camera_from_world, following the tutorial).
   - The UV orientation of the textured GLB.
   - The spz colour field (we write SH DC like PLY `f_dc`).
   - MapAnything `img_no_norm` shape and the intrinsics rescale.
4. Run the smoke test in `docs/3d-intelligence/deployment.md#production-rollout-plan`.

Known limits: defect boxes come from the original frames, while `cameras.json` intrinsics belong
to the undistorted COLMAP frames. Lens distortion can shift a pin by a few pixels. Texture
seams are not blended yet.

The wire contract is defined in
`packages/three_d_service/src/oneova3d/ai_router/providers/self_hosted.py`.
