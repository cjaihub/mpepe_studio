"""Generative gap fill for surfaces the camera never saw — TRELLIS.2 (MIT) only.

STATUS: NOT RUN ON A GPU YET. Off unless OVA3D_TRELLIS_ENABLED=1 and the scan image was built
with WITH_TRELLIS2=1. TRELLIS.2's GLB export calls nvdiffrast; `import oneova_raster` first
installs Oneova's MIT `nvdiffrast.torch` stand-in (workstream E), so NVIDIA's research-only code
is never loaded. CuMesh / FlexGEMM licences must be confirmed before enabling in production.

Method: generate a full shape from the sharpest masked frame, scale/align it to the scan
(bounding box, then ICP), and keep only generated triangles that lie where the scan has no
surface AND no camera looked. Everything the camera saw stays reconstructed from real pixels.
"""

from __future__ import annotations

import io
import json
import os
from typing import Any

import numpy as np

TRELLIS2_MODEL = os.environ.get("OVA3D_TRELLIS2_WEIGHTS", "microsoft/TRELLIS.2-4B")
_pipeline: Any = None


def _trellis2():
    global _pipeline
    if _pipeline is None:
        import oneova_raster

        oneova_raster.install()  # must run before any TRELLIS.2 / o_voxel import
        from trellis2.pipelines import Trellis2ImageTo3DPipeline

        _pipeline = Trellis2ImageTo3DPipeline.from_pretrained(TRELLIS2_MODEL)
        _pipeline.cuda()
    return _pipeline


def trellis2_glb(image, texture_size: int = 2048) -> bytes:
    """README usage: pipeline.run(image)[0] → o_voxel.postprocess.to_glb(...)."""
    import oneova_raster

    oneova_raster.install()  # before o_voxel imports nvdiffrast
    import o_voxel

    mesh = _trellis2().run(image)[0]
    mesh.simplify(16_777_216)
    glb = o_voxel.postprocess.to_glb(
        vertices=mesh.vertices, faces=mesh.faces, attr_volume=mesh.attrs, coords=mesh.coords,
        attr_layout=mesh.layout, voxel_size=mesh.voxel_size, aabb=[[-0.5, -0.5, -0.5], [0.5, 0.5, 0.5]],
        decimation_target=500_000, texture_size=texture_size, remesh=True, remesh_band=1, remesh_project=0,
        verbose=False)
    buf = io.BytesIO()
    glb.export(buf, file_type="glb")
    return buf.getvalue()


def generative_fill(io_, mesh, cams: list[dict], params: dict[str, Any]):
    import open3d as o3d
    import trimesh
    from PIL import Image

    from .tasks import _face_views, _join, _load_manifest

    refs = params["refs"]
    manifest = _load_manifest(io_, refs)
    cam_doc = json.loads(io_.download(refs["cameras"]))
    # Sharpest frame that faces the item (manifest order is by time; middle frames are steadiest).
    frame = cams[len(cams) // 2]
    image = Image.open(io.BytesIO(io_.download(_join(cam_doc.get("framesUri") or manifest["framesUri"],
                                                     frame["file"])))).convert("RGBA")
    gen = trimesh.load(io.BytesIO(trellis2_glb(image)), file_type="glb", force="mesh", process=False)

    # Align: bounding boxes first (TRELLIS output is in a unit cube, +Y up like glTF), then ICP.
    scale = float(np.max(mesh.extents) / max(np.max(gen.extents), 1e-6))
    gen.apply_scale(scale)
    gen.apply_translation(mesh.bounds.mean(0) - gen.bounds.mean(0))
    src = o3d.geometry.PointCloud(o3d.utility.Vector3dVector(gen.sample(20_000)))
    dst = o3d.geometry.PointCloud(o3d.utility.Vector3dVector(mesh.sample(20_000)))
    dst.estimate_normals()
    reg = o3d.pipelines.registration.registration_icp(
        src, dst, max(mesh.extents) * 0.05, np.eye(4),
        o3d.pipelines.registration.TransformationEstimationPointToPlane())
    gen.apply_transform(reg.transformation)

    # Keep generated faces far from the scanned surface and never seen by any camera.
    _, dist, _ = trimesh.proximity.closest_point(mesh, gen.triangles_center)
    seen, _ = _face_views(gen, cams)
    keep = (dist > max(mesh.extents) * 0.01) & (seen < 0)
    if not keep.any():
        return mesh, False
    patch = gen.submesh([np.nonzero(keep)[0]], append=True)
    return trimesh.util.concatenate([mesh, patch]), True
