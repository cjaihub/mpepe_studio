"""The 3D editing API surface."""

from __future__ import annotations

import pytest
from conftest import H, drain, jpeg, upload_images

from oneova3d.domain.glb import Glb


@pytest.fixture
async def ready(client, container):
    keys = await upload_images(container)
    r = await client.post("/api/v1/3d/generate", headers=H["seller"],
                          json={"product_id": "prod1", "media_type": "images", "media_paths": keys})
    assert r.status_code == 202
    await drain(container)
    e = await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])
    return e.headers["etag"]


def w(rev):
    return {**H["seller"], "If-Match": rev}


async def test_save_requires_if_match_and_detects_conflicts(client, ready):
    body = {"lighting": {"preset": "warm", "exposure": 1.2}}
    assert (await client.patch("/api/v1/3d/models/prod1", headers=H["seller"], json=body)).status_code == 428
    ok = await client.patch("/api/v1/3d/models/prod1", headers=w(ready), json=body)
    assert ok.status_code == 200
    stale = await client.patch("/api/v1/3d/models/prod1", headers=w(ready), json={"camera": {"theta_deg": 10}})
    assert stale.status_code == 409


async def test_materials_lighting_camera_and_versions(client, container, ready):
    r = await client.patch("/api/v1/3d/models/prod1/materials", headers=w(ready),
                           json={"materials": [{"index": 0, "base_color": {"r": 1, "g": 0, "b": 0},
                                                "roughness": 0.2}]})
    assert r.status_code == 200, r.text
    rev = r.headers["etag"]
    r = await client.patch("/api/v1/3d/models/prod1/lighting", headers=w(rev),
                           json={"lighting": {"preset": "outdoor", "exposure": 1.5}})
    rev = r.headers["etag"]
    r = await client.patch("/api/v1/3d/models/prod1/camera", headers=w(rev),
                           json={"camera": {"theta_deg": 45, "phi_deg": 60, "radius_pct": 120}})
    rev = r.headers["etag"]
    assert r.json()["version"]["edit_state"]["materials"][0]["roughness"] == 0.2
    bad = await client.patch("/api/v1/3d/models/prod1/materials", headers=w(rev),
                             json={"materials": [{"index": 9}]})
    assert bad.status_code == 422
    invalid = await client.patch("/api/v1/3d/models/prod1/lighting", headers=w(rev),
                                 json={"lighting": {"preset": "disco"}})
    assert invalid.status_code == 422

    versions = (await client.get("/api/v1/3d/models/prod1/versions", headers=H["seller"])).json()["versions"]
    assert [v["source"] for v in versions] == ["edit", "edit", "edit", "generation"]

    preview = await client.post("/api/v1/3d/models/prod1/preview", headers=H["seller"])
    assert preview.status_code == 200
    lod0_url = preview.json()["lods"][0]["url"]
    key = lod0_url.split("storage.local/")[1].split("?")[0]
    glb = Glb.parse(await container.deps.storage.get(key))
    pbr = glb.doc["materials"][0]["pbrMetallicRoughness"]
    assert pbr["baseColorFactor"] == [1, 0, 0, 1] and pbr["roughnessFactor"] == 0.2
    assert preview.json()["lighting"]["preset"] == "outdoor"


async def test_texture_upload_bakes_into_glb(client, container, ready):
    from io import BytesIO

    from PIL import Image

    buf = BytesIO()
    Image.new("RGB", (256, 256), (10, 120, 200)).save(buf, format="PNG")
    r = await client.post("/api/v1/3d/models/prod1/textures", headers=w(ready),
                          files={"file": ("t.png", buf.getvalue(), "image/png")}, data={"material_index": "0"})
    assert r.status_code == 200, r.text
    preview = (await client.post("/api/v1/3d/models/prod1/preview", headers=H["seller"])).json()
    key = preview["lods"][0]["url"].split("storage.local/")[1].split("?")[0]
    glb = Glb.parse(await container.deps.storage.get(key))
    assert "baseColorTexture" in glb.doc["materials"][0]["pbrMetallicRoughness"]
    assert glb.stats().textures == 1
    # Not an image → rejected
    r2 = await client.post("/api/v1/3d/models/prod1/textures", headers=w(r.headers["etag"]),
                           files={"file": ("x.png", b"<?php evil", "image/png")})
    assert r2.status_code == 422


async def test_publish_revert_and_delete_rules(client, container, ready):
    pub = await client.post("/api/v1/3d/models/prod1/publish", headers=w(ready))
    first_version = pub.json()["version_id"]
    e = await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])
    rev = e.headers["etag"]
    r = await client.patch("/api/v1/3d/models/prod1/materials", headers=w(rev),
                           json={"materials": [{"index": 0, "metallic": 1}]})
    rev = r.headers["etag"]
    pub2 = await client.post("/api/v1/3d/models/prod1/publish", headers=w(rev))
    assert pub2.status_code == 200
    second = pub2.json()["version_id"]
    rev = (await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])).headers["etag"]

    # Live version can't be deleted
    d = await client.delete(f"/api/v1/3d/models/prod1/versions/{second}", headers=H["seller"])
    assert d.status_code == 409

    rv = await client.post("/api/v1/3d/models/prod1/revert", headers=w(rev), json={"publish": True})
    assert rv.status_code == 200, rv.text
    assert rv.json()["status"] == "published" and rv.json()["source"] == "revert"
    buyer = (await client.get("/api/v1/3d/models/prod1", headers=H["buyer"])).json()
    assert buyer["version_id"] == rv.json()["version_id"]

    # Archived versions can be deleted
    d = await client.delete(f"/api/v1/3d/models/prod1/versions/{second}", headers=H["seller"])
    assert d.status_code == 204
    ids = [v["version_id"] for v in
           (await client.get("/api/v1/3d/models/prod1/versions", headers=H["seller"])).json()["versions"]]
    assert second not in ids and first_version in ids


async def test_quality_gate_blocks_publish_unless_admin_override(client, container):
    import httpx
    from conftest import fake_specs, make_container

    from oneova3d.main import create_app

    c = make_container(specs=fake_specs(**{"fake-vision": {"quality_score": 0.1}}))
    app = create_app(c.settings, c)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://t") as cl:
        keys = await upload_images(c)
        await cl.post("/api/v1/3d/generate", headers=H["seller"],
                      json={"product_id": "prod1", "media_type": "images", "media_paths": keys})
        await drain(c)
        e = await cl.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])
        assert e.json()["draft"]["quality"]["passed"] is False
        rev = e.headers["etag"]
        blocked = await cl.post("/api/v1/3d/models/prod1/publish", headers=w(rev))
        assert blocked.status_code == 409 and blocked.json()["error"]["code"] == "quality_gate_failed"
        seller_override = await cl.post("/api/v1/3d/models/prod1/publish", headers=w(rev),
                                        json={"override_quality": True})
        assert seller_override.status_code == 409
        admin = await cl.post("/api/v1/3d/models/prod1/publish", headers={**H["admin"], "If-Match": rev},
                              json={"override_quality": True})
        assert admin.status_code == 200


async def test_ai_improve_compress_regenerate_export(client, container, ready):
    r = await client.post("/api/v1/3d/models/prod1/ai/improve", headers=H["seller"])
    assert r.status_code == 202, r.text
    busy = await client.post("/api/v1/3d/models/prod1/compress", headers=H["seller"])
    assert busy.status_code == 409  # one job at a time per product
    await drain(container)
    r = await client.post("/api/v1/3d/models/prod1/compress", headers=H["seller"])
    assert r.status_code == 202
    await drain(container)
    r = await client.post("/api/v1/3d/models/prod1/ai/regenerate", headers=H["seller"])
    assert r.status_code in (200, 202), r.text
    await drain(container)
    sources = [v["source"] for v in
               (await client.get("/api/v1/3d/models/prod1/versions", headers=H["seller"])).json()["versions"]]
    assert sources[:3] == ["regenerate", "compress", "ai_improve"]
    # Compress keeps USDZ; export of an available format is immediate.
    ex = await client.post("/api/v1/3d/models/prod1/export", headers=H["seller"], json={"formats": ["glb", "usdz"]})
    assert ex.status_code == 200 and ex.json()["ready"] is True

    # After a material edit USDZ is stale → export runs a job.
    rev = (await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller"])).headers["etag"]
    await client.patch("/api/v1/3d/models/prod1/materials", headers=w(rev),
                       json={"materials": [{"index": 0, "roughness": 0.9}]})
    ex = await client.post("/api/v1/3d/models/prod1/export", headers=H["seller"], json={"formats": ["usdz"]})
    assert ex.status_code == 202
    await drain(container)
    ex = await client.post("/api/v1/3d/models/prod1/export", headers=H["seller"], json={"formats": ["usdz"]})
    assert ex.status_code == 200 and ex.json()["assets"]["usdz"]


async def test_other_seller_cannot_edit(client, ready):
    r = await client.get("/api/v1/3d/models/prod1/editor", headers=H["seller2"])
    assert r.status_code == 403
    r = await client.patch("/api/v1/3d/models/prod1", headers={**H["buyer"], "If-Match": ready},
                           json={"camera": {"theta_deg": 1}})
    assert r.status_code == 403


def test_jpeg_helper_differs():
    assert jpeg(1) != jpeg(2)
