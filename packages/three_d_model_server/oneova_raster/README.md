# oneova_raster

A small, MIT-licensed, pure-PyTorch stand-in for the parts of `nvdiffrast` that
TRELLIS and TRELLIS.2 need to export a GLB. Once installed, `import nvdiffrast.torch as dr`
loads this package, so nvdiffrast never has to be in the product image.

## Why it exists (license)

TRELLIS and TRELLIS.2 are MIT, but their GLB export imports NVIDIA's **nvdiffrast**, which
is under the *NVIDIA Source Code License*. Section 3.3 of that license allows use only
"non-commercially", meaning research or evaluation. Oneova runs a commercial marketplace,
so we can't ship nvdiffrast in a paid product. This package was written from nvdiffrast's
public API docs (function names, tensor shapes, conventions). It does **not** copy or
adapt nvdiffrast source code, so only the MIT license in `LICENSE` applies.

> Heads-up for the same audit: TRELLIS v1 `to_glb` also renders 100 views with
> `GaussianRenderer`, which uses `diff_gaussian_rasterization` (Inria Gaussian-Splatting
> license, also non-commercial). This package doesn't replace that one.

## What the upstream export paths call

| Caller | Calls |
|---|---|
| TRELLIS.2 `o-voxel/o_voxel/postprocess.py` `to_glb` | `RasterizeCudaContext()`, `rasterize(ctx, uv_clip, faces_chunk, resolution=[S,S])` (100k-face chunks, `grad_db` left at its default of True), `interpolate(verts[None], rast, faces)` |
| TRELLIS.2 `trellis2/pipelines/trellis2_texturing.py` | same as above, all faces in one call |
| TRELLIS v1 `trellis/utils/postprocessing_utils.py` | `dr.texture(texture, uv, uv_dr)` (bake `mode='opt'`: Adam optimises the texture **through** this call, so it must be differentiable; defaults are `linear-mipmap-linear` + `wrap`), plus everything reached through `utils3d.torch` (`utils3d@9a4eb15`) |
| `utils3d.torch.rasterize_triangle_faces` (v1 `_fill_holes`, `bake_texture`) | `RasterizeCudaContext(device=)`, `RasterizeGLContext` (type hints), `rasterize(..., resolution=[H,W], grad_db=True)` with perspective cameras, `interpolate(uv, rast, faces, rast_db, diff_attrs='all')` |
| Renderers (`trellis/renderers/mesh_renderer.py`, `trellis2/renderers/*`) | also `antialias` and `DepthPeeler`. These are only for previews, not on the export path. They import fine but **raise `NotImplementedError` if called**. |

## What's implemented

* `rasterize(ctx, pos, tri, resolution, ranges=None, grad_db=True)` in instance mode
  (`pos` is `(B,V,4)` clip space). Output `(B,H,W,4)` = `(u, v, z/w, tri_id+1)`, with 0 in
  every channel where nothing is drawn. Pixel `(i, j)` has its centre at clip
  `((2j+1)/W-1, (2i+1)/H-1)`, so **row 0 is clip y = -1**. Barycentrics are
  perspective-correct, with `p = u·v0 + v·v1 + (1-u-v)·v2`. The nearest `z/w` wins, and
  pixels with `z/w` outside [-1, 1] are clipped. Triangles crossing `w = 0` are handled
  with homogeneous rasterization. Zero-area triangles are skipped and there is no
  back-face culling. `rast_db` = `(du/dX, du/dY, dv/dX, dv/dY)` per pixel. Gradients flow
  back to `pos`.
* `interpolate(attr, rast, tri, rast_db=None, diff_attrs=None)`: `attr` is `(V,C)` or
  `(B,V,C)`. It returns `(out, out_da)`, where `out_da` holds `(dA/dX, dA/dY)` for each
  attribute you ask for (`'all'` or a list of indices). Gradients flow to `attr`, `rast`
  and `rast_db`.
* `texture(tex, uv, uv_da=None, mip_level_bias=None, filter_mode='auto',
  boundary_mode='wrap', max_mip_level=None)` for 2D textures: `nearest`, `linear`,
  `linear-mipmap-nearest` and `linear-mipmap-linear`; `wrap`, `clamp` and `zero` borders.
  It builds its own box-filtered mip chain, and everything is differentiable.
* Shared edges are watertight. A pixel centre on an edge is always covered, and exactly
  one triangle wins it.

Work runs in chunks capped by the number of *candidate pixels* (pixels inside a
triangle's bounding box). The cap defaults to 8M (about 1.2 GB of scratch memory). Change
it with `oneova_raster.set_chunk_pixels(n)` or the `ONEOVA_RASTER_CHUNK_PIXELS` env var.
Measured on CPU: a 1M-face UV atlas at 4096² took 35 s with 2.8 GB peak memory, so it
fits easily on a 24 GB L4. Everything runs on CPU and CUDA.

## Known differences from nvdiffrast (not checked against it on a GPU)

* **Edge ownership:** nvdiffrast snaps vertices to a sub-pixel grid and applies a fill
  rule, so a pixel centre sitting exactly on an edge, or one ULP from it, can go to a
  different triangle, or to none on an outer edge. Here the edge test is inclusive, so
  outer-edge pixels that land exactly on the edge are drawn.
* **Equal-depth ties:** the lowest triangle id wins. This matters for UV atlases, where
  every z is 0, but only where UV islands overlap.
* **Texture LOD:** uses `0.5·log2` of the footprint's major axis squared, in level-0
  texels. Mip levels for odd sizes use area resampling. Values in the middle of a level
  could differ slightly from nvdiffrast.
* **Not implemented:** `antialias`, `DepthPeeler`, `texture_construct_mip`, range mode
  (`ranges=`), cube maps, and passing a prebuilt `mip`.

## How to use it in `server.py` (owned by workstream B)

Call `install()` **before** anything imports `trellis`, `trellis2`, `o_voxel` or `utils3d`:

```python
import oneova_raster          # packages/three_d_model_server/oneova_raster
oneova_raster.install()       # `import nvdiffrast.torch` now loads oneova_raster.dr
```

Dockerfile: `COPY oneova_raster /app/oneova_raster` (`/app` is already the working
directory, so it's importable), and drop `--nvdiffrast` from the TRELLIS `setup.sh` flags.

## Tests

```bash
cd packages/three_d_model_server && python -m pytest oneova_raster/tests -q
```

These check the conventions on CPU: pixel-centre and row order, barycentrics against a
float64 reference, perspective correctness, no gaps across shared edges on random meshes,
empty pixels are zero, depth test and clipping, chunked runs give identical results, a
TRELLIS.2-style chunked loop, `interpolate` against a hand computation and finite
differences, texture filtering/borders/mips, gradients, coverage ratio on a random
1024² UV atlas, and `install()`.
